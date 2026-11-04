// components/dual-mode/roles.q — dual-mode as contributions to roles that already exist
// (tests/resolver/FORMAT.md). Transcribed from components/dual-mode/scripts/hooks.sh.
//
// Nothing here asks "is query-scaling attached?". The stack answers it: when it has worker HDBs
// (role HDB_N) the indexes live on them, otherwise on the core HDB. One rule, .dm.vec below, picks
// the vector-holding hdb-stores for both shapes; the writer, -buildIndex, the reader links and the
// readiness check all derive from it.

// ---- the vector HDBs (comp_dual_mode_i_is_vector + the DM_SCALED branch of core_args) ----------
// Worker HDBs exist: the first VECTOR_HDB_COUNT of them (unset/empty = all). None: the core HDB.
.dm.vec:{[s]
  w:select from s where role=`HDB_N;
  c:.res.env`VECTOR_HDB_COUNT; n:$[0=count c;0W;"J"$c];
  $[count w; exec name from w where index<n; exec name from s where role=`HDB]};

// The writer: the first vector HDB (the core HDB, or HDB_0), or every vector HDB if INDEX_PER_HDB=1.
.dm.writer:{[s] v:.dm.vec s; $[(1#"1")~.res.env`INDEX_PER_HDB; v; 1#v]};

.dm.isVec:{[i;s] i[`name] in .dm.vec s};
.dm.isWriter:{[i;s] i[`name] in .dm.writer s};
.dm.scaled:{[s] any s[`role]=`HDB_N};

// ---- settings ----------------------------------------------------------------------------------
.res.append `var`value`sep!(`SCHEMA_DIR; "$RA_HOME/components/dual-mode/schemas"; ":");

// ---- extension files (ra_add_ext) ---------------------------------------------------------------
.res.ext `stage`select`files!(`all; (enlist `kind)!enlist `q; enlist "components/dual-mode/src/catalog-ext.q");
.res.ext `select`files!((enlist `role)!enlist `GW;    enlist "components/dual-mode/src/gw-ext.q");
.res.ext `select`files!((enlist `role)!enlist `BATCH; enlist "components/dual-mode/src/batch-ext.q");
.res.ext `select`files!((enlist `role)!enlist `QR;    enlist "components/dual-mode/src/qr-ext.q");
.res.ext `select`files!((enlist `role)!enlist `QP_N;  enlist "components/dual-mode/src/qp-ext.q");

// Every hdb-store gets hdb-ext.q: the core HDB always (RA_EXT_HDB), and each HDB_i when scaled.
// -buildIndex on the vector ones, -vectorWriter on the writer(s).
.res.ext `select`files`args!(
  (enlist `provides)!enlist `$"hdb-store";
  enlist "components/dual-mode/src/hdb-ext.q";
  (.res.when[.dm.isVec;("-buildIndex";"1")];
   .res.when[.dm.isWriter;("-vectorWriter";"1")]));

// ---- readiness (comp_dual_mode_verify) ----------------------------------------------------------
// Scaled: a worker advertising vectorCapable, asked of the router. Otherwise: the core HDB itself.
.res.ext `select`when`set!(
  (enlist `role)!enlist `QR; {[i;s] .dm.scaled s};
  (enlist `ready)!enlist (`q;"0<count select from WORKERS where alive, {`vectorCapable in x} each caps"));
.res.ext `select`when`set!(
  (enlist `role)!enlist `HDB; {[i;s] not .dm.scaled s};
  (enlist `ready)!enlist (`q;"1b~.hdb.capability[`vectorCapable]"));

// ---- reader index links (comp_dual_mode_i_reader_links) -----------------------------------------
// Readers share the writer's persisted index: <HDB_DIR>/../aiu/HDB_k/default -> ../HDB_0/default.
// Per-instance steps: one set for each worker HDB that is a vector READER (a vector HDB other than HDB_0).
.dm.ownIndex:{[] (1#"1")~.res.env`INDEX_PER_HDB};
.dm.reader:{[i;s] (i[`index]>0) and .dm.isVec[i;s]};
// <dirname HDB_DIR>/aiu/<name>, as comp_dual_mode_i_reader_links computes it. Lambda-returned args are
// not $VAR-expanded, so the env is read here.
.dm.aiu:{[i] d:.res.env`HDB_DIR; d:$["/"~last d; -1_d; d]; ((d til last where d="/"),"/aiu/"),string i`name};
.dm.hdbN:(enlist `role)!enlist `HDB_N;
.res.prepare `op`select`when`args!(`mkdir; .dm.hdbN; {[i;s] .dm.reader[i;s] and not .dm.ownIndex[]}; {[i;s] enlist .dm.aiu i});
.res.prepare `op`select`when`args!(`rm;    .dm.hdbN; {[i;s] .dm.reader[i;s] and not .dm.ownIndex[]}; {[i;s] enlist .dm.aiu[i],"/default"});
.res.prepare `op`select`when`args!(`link;  .dm.hdbN; {[i;s] .dm.reader[i;s] and not .dm.ownIndex[]}; {[i;s] ("../HDB_0/default"; .dm.aiu[i],"/default")});
// INDEX_PER_HDB=1: every reader is its own writer; drop a leftover shared symlink, and only a symlink
.res.prepare `op`select`when`args!(`unlink; .dm.hdbN; {[i;s] .dm.reader[i;s] and .dm.ownIndex[]}; {[i;s] enlist .dm.aiu[i],"/default"});
