// components/dual-mode/component.q — manifest (pure data, one definition per line)
//
// Dual mode: unstructured text and its embeddings stored beside the structured tables in the
// same KDB-X database, searched with dense (HNSW), lexical (BM25) and hybrid retrieval through
// the same gateway API. Adds the content/vectors role tables, index build/load on vector HDBs,
// the search entry points, and the offline embedding pipeline. No new long-running process.
.comp.name:`$"dual-mode";
.comp.requires:`$("query-api";"batch-ingest");
.comp.version:"0.1.0";
.comp.core:"2.0.0";
.comp.modules:enlist `kx.ai;

// ---- contract (ADDONS.md) ----------------------------------------------------------------------------
// The indexes live on the worker HDBs when query-scaling runs any (RA_SCALE > 0), otherwise on the core HDB.
// The computed settings at the end of the defaults name them (DM_VECTOR_HDBS, DM_WRITER_HDBS) and the shape
// (DM_SCALED, DM_UNSCALED); the extensions and the readiness check target those settings.

// Settings. The producer (scripts/embed_text.py) and the query side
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
// The index directory, a shared directory: each vector HDB keeps <AIU_DIR>/<procName> (a reader's default/ links
// to the writer's). Beside HDB_DIR by default, never inside it, where the HDB's \l . would mis-load it.
.comp.defaults[`AIU_DIR]:{[] d:.res.env`HDB_DIR; d:$["/"~last d;-1_d;d]; ((last where d="/")#d),"/aiu"};
.comp.defaults[`DM_PYTHON]:"";                       // the embedding scripts' Python: empty = .venv, else python3
.comp.defaults[`HF_HUB_OFFLINE]:"1";                 // offline model loading (scripts/prestage-models.sh)
.comp.defaults[`TRANSFORMERS_OFFLINE]:"1";
// The shape, and the vector HDBs: the first VECTOR_HDB_COUNT worker HDBs (empty = all), else the core HDB.
// The writer is the first vector HDB, or every one if INDEX_PER_HDB=1. Instance names, space-separated.
.dm.scaled:{[] ((`$"query-scaling") in `$" " vs .res.env`RA_COMPONENTS)&0<"J"$.res.env`RA_SCALE};
.comp.defaults[`DM_SCALED]:{[] $[.dm.scaled[];"1";""]};
.comp.defaults[`DM_UNSCALED]:{[] $[.dm.scaled[];"";"1"]};
.comp.defaults[`DM_VECTOR_HDBS]:{[]
  if[not .dm.scaled[]; :"HDB"];
  c:.res.env`VECTOR_HDB_COUNT; n:("J"$.res.env`RA_SCALE)&$[count c;0^"J"$c;0W];
  " " sv {"HDB_",string x} each til n};
.comp.defaults[`DM_WRITER_HDBS]:{[] v:" " vs .res.env`DM_VECTOR_HDBS; " " sv $[(1#"1")~.res.env`INDEX_PER_HDB;v;1#v]};
// The vector workers' QPs, which report their readiness when scaled: QP_i for each vector HDB_i.
.comp.defaults[`DM_VECTOR_QPS]:{[] $[.dm.scaled[];ssr[.res.env`DM_VECTOR_HDBS;"HDB_";"QP_"];""]};

.comp.catalog:enlist "components/dual-mode/src/catalog-ext.q";
// The text-contract schemas (content, vectors) join SCHEMA_DIR, whoever set it
.comp.schemas:enlist "components/dual-mode/schemas";

// Every HDB gets hdb-ext.q, with -buildIndex on the vector ones and -vectorWriter on the writer(s).
// Readiness: when scaled, each vector worker's QP once the QR has it as vectorCapable (each process reports its
// own readiness; the QR stays shallow); otherwise the core HDB once its index is loaded.
// Every vector HDB writes the index directory: the writer persists the index, and each reader makes its own
// <AIU_DIR>/<procName> and its default/ link. They all run the same code (hdb-ext.q), which decides which builds.
.comp.extend:flip `role`load`args`when`writes`ready!flip (
  (`GW;               enlist "components/dual-mode/src/gw-ext.q";    ();                     `;           `symbol$(); ());
  (`BATCH;            enlist "components/dual-mode/src/batch-ext.q"; ();                     `;           `symbol$(); ());
  (`QR;               enlist "components/dual-mode/src/qr-ext.q";    ();                     `;           `symbol$(); ());
  (`QP_N;             enlist "components/dual-mode/src/qp-ext.q";    ();                     `;           `symbol$(); ());
  (`HDB`HDB_N;        enlist "components/dual-mode/src/hdb-ext.q";   ();                     `;           `symbol$(); ());
  ("$DM_VECTOR_HDBS"; ();                                            ("-buildIndex";"1");    `;           enlist `AIU_DIR; ());
  ("$DM_WRITER_HDBS"; ();                                            ("-vectorWriter";"1");  `;           `symbol$(); ());
  ("$DM_VECTOR_QPS";  (); (); `DM_SCALED;   `symbol$(); (`q;".qp.registered and `vectorCapable in .qp.ackCaps"));
  (`HDB;              (); (); `DM_UNSCALED; `symbol$(); (`q;"1b~.hdb.capability[`vectorCapable]")));

// Reader index links: a vector worker HDB that is not the writer links its index to HDB_0's at start-up
// (hdb-ext.q, .hdb.aiu.links), so there is nothing to prepare here.
