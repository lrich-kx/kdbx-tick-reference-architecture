// components/dual-mode/component.q — manifest (pure data, one definition per line)
//
// Dual mode: unstructured text and its embeddings stored beside the structured tables in the
// same KDB-X database, searched with dense (HNSW), lexical (BM25) and hybrid retrieval through
// the same gateway API. Adds the content/vectors role tables, index build/load on vector HDBs,
// the search entry points, and the offline embedding pipeline. No new long-running process.
.comp.name:`$"dual-mode";
.comp.requires:`$("query-api";"batch-ingest");
.comp.processes:`symbol$();
.comp.overrides:`symbol$();
.comp.extends:`HDB`GW;
.comp.env:`AIU_LIB`EMBED_MODEL`EMBED_DIMS`EMBED_METRIC`EMBED_PASSAGE_PREFIX`EMBED_QUERY_PREFIX`EMBED_HNSW_M`EMBED_HNSW_EFC`EMBED_HNSW_EFSEARCH`SEARCH_PARAM_MODE`VECTOR_HDB_COUNT`INDEX_PER_HDB`DM_PYTHON`HF_HUB_OFFLINE`TRANSFORMERS_OFFLINE;
.comp.tiers:`symbol$();
.comp.version:"0.1.0";
.comp.core:"1.0.0";
.comp.modules:enlist `kx.ai;

// ---- contract (ADDONS.md) ----------------------------------------------------------------------------
// Nothing here asks "is query-scaling attached?". The stack answers it: when it has worker HDBs (role HDB_N)
// the indexes live on them, otherwise on the core HDB. One rule, .dm.vec, picks the vector-holding HDBs for
// both shapes; the writer, -buildIndex, the reader links and the readiness check all derive from it.
// (The lambdas below go with ticket 07: contracts become data.)

// The vector HDBs: the first VECTOR_HDB_COUNT worker HDBs (unset/empty = all), or else the core HDB.
.dm.vec:{[s]
  w:select from s where role=`HDB_N;
  c:.res.env`VECTOR_HDB_COUNT; n:$[0=count c;0W;"J"$c];
  $[count w; exec name from w where index<n; exec name from s where role=`HDB]};
// The writer: the first vector HDB (the core HDB, or HDB_0), or every vector HDB if INDEX_PER_HDB=1.
.dm.writer:{[s] v:.dm.vec s; $[(1#"1")~.res.env`INDEX_PER_HDB; v; 1#v]};
.dm.isVec:{[i;s] i[`name] in .dm.vec s};
.dm.isWriter:{[i;s] i[`name] in .dm.writer s};
.dm.scaled:{[s] any s[`role]=`HDB_N};

// Settings (component.env keeps a copy for launch.sh). The producer (scripts/embed_text.py) and the query side
// (scripts/embed_query.py, the MCP server) must agree on model, dimension, metric and prefixes; set EMBED_MODEL,
// EMBED_DIMS and EMBED_*_PREFIX together.
.comp.defaults[`AIU_LIB]:"$RA_HOME/components/dual-mode/utils/ai_utilities.q";
.comp.defaults[`EMBED_MODEL]:"sentence-transformers/all-MiniLM-L6-v2";
.comp.defaults[`EMBED_DIMS]:"384";
.comp.defaults[`EMBED_METRIC]:"CS";                  // CS (cosine) | L2 | IP
.comp.defaults[`EMBED_PASSAGE_PREFIX]:"";            // asymmetric models need e.g. "passage: "
.comp.defaults[`EMBED_QUERY_PREFIX]:"";              // ... and "query: "
// HNSW tunables, empty = library defaults (M=32, efConstruction=64, efSearch=2*n). M and efC are baked at build
// time (reload-hdb.sh --rebuild); efSearch applies on restart.
.comp.defaults[`EMBED_HNSW_M]:"";
.comp.defaults[`EMBED_HNSW_EFC]:"";
.comp.defaults[`EMBED_HNSW_EFSEARCH]:"";
// permissive: a missing `table or `index defaults to the vectors role and hnsw0; strict: both are required
.comp.defaults[`SEARCH_PARAM_MODE]:"permissive";
// With query-scaling: how many worker HDBs hold the indexes (the first N; empty = all). INDEX_PER_HDB=1 makes
// every vector HDB its own writer (N builds, N copies) instead of HDB_0 writing and the rest reading its copy.
.comp.defaults[`VECTOR_HDB_COUNT]:"1";
.comp.defaults[`INDEX_PER_HDB]:"0";
.comp.defaults[`DM_PYTHON]:"";                       // the embedding scripts' Python: empty = .venv, else python3
.comp.defaults[`HF_HUB_OFFLINE]:"1";                 // offline model loading (scripts/prestage-models.sh)
.comp.defaults[`TRANSFORMERS_OFFLINE]:"1";
// The text-contract schemas join the core's (core's SCHEMA_DIR, then ours), unless the environment sets it
.comp.defaults[`SCHEMA_DIR]:{[] o:.res.env`SCHEMA_DIR; $[count o;o,":";""],"$RA_HOME/components/dual-mode/schemas"};
.comp.catalog:enlist "components/dual-mode/src/catalog-ext.q";

// Every HDB gets hdb-ext.q, with -buildIndex on the vector ones and -vectorWriter on the writer(s).
// Readiness: when scaled, a worker advertising vectorCapable, asked of the router; otherwise the core HDB.
.comp.extend:flip `role`load`args`when`ready!flip (
  (`GW;        enlist "components/dual-mode/src/gw-ext.q";    (); `; ());
  (`BATCH;     enlist "components/dual-mode/src/batch-ext.q"; (); `; ());
  (`QR;        enlist "components/dual-mode/src/qr-ext.q";    (); `; ());
  (`QP_N;      enlist "components/dual-mode/src/qp-ext.q";    (); `; ());
  (`HDB`HDB_N; enlist "components/dual-mode/src/hdb-ext.q";
    (.res.when[.dm.isVec;("-buildIndex";"1")]; .res.when[.dm.isWriter;("-vectorWriter";"1")]); `; ());
  (`QR;  (); (); {[i;s] .dm.scaled s};
    (`q;"0<count select from WORKERS where alive, {`vectorCapable in x} each caps"));
  (`HDB; (); (); {[i;s] not .dm.scaled s}; (`q;"1b~.hdb.capability[`vectorCapable]")));

// ---- reader index links (comp_dual_mode_i_reader_links; ticket 12 moves these into the HDB itself) ----
// Readers share the writer's persisted index: <HDB_DIR>/../aiu/HDB_k/default -> ../HDB_0/default.
.dm.ownIndex:{[] (1#"1")~.res.env`INDEX_PER_HDB};
.dm.reader:{[i;s] (i[`index]>0) and .dm.isVec[i;s]};
// <dirname HDB_DIR>/aiu/<name>. Lambda-returned args are not $VAR-expanded, so the env is read here.
.dm.aiu:{[i] d:.res.env`HDB_DIR; d:$["/"~last d; -1_d; d]; ((d til last where d="/"),"/aiu/"),string i`name};
.res.prepare `op`role`when`args!(`mkdir;  `HDB_N; {[i;s] .dm.reader[i;s] and not .dm.ownIndex[]}; {[i;s] enlist .dm.aiu i});
.res.prepare `op`role`when`args!(`rm;     `HDB_N; {[i;s] .dm.reader[i;s] and not .dm.ownIndex[]}; {[i;s] enlist .dm.aiu[i],"/default"});
.res.prepare `op`role`when`args!(`link;   `HDB_N; {[i;s] .dm.reader[i;s] and not .dm.ownIndex[]}; {[i;s] ("../HDB_0/default"; .dm.aiu[i],"/default")});
// INDEX_PER_HDB=1: every reader is its own writer; drop a leftover shared symlink, and only a symlink
.res.prepare `op`role`when`args!(`unlink; `HDB_N; {[i;s] .dm.reader[i;s] and .dm.ownIndex[]}; {[i;s] enlist .dm.aiu[i],"/default"});
