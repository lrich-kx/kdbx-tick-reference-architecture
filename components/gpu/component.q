// components/gpu/component.q — manifest (pure data, one definition per line)
//
// GPU acceleration: a GPU-resident CAGRA dense index (kx.cuvs) as a second selectable backend
// beside dual-mode's HNSW — callers pick it purely by index name (`cagra0) through the same
// .api.searchVec — served only by designated HDBs (-cuvsServe 1), built once and persisted to
// CAGRA_INDEX_HOME, loaded lazily into VRAM; plus kx.gpu benchmarks of structured analytics
// (cpu-vs-gpu/, gpu-benchmark.q) that need only the core. No new process.
.comp.name:`gpu;
.comp.requires:enlist `$"dual-mode";
.comp.processes:`symbol$();
.comp.overrides:`symbol$();
.comp.extends:`HDB`GW;
.comp.env:`CUVS_ENABLE`CUVS_HDB_COUNT`CAGRA_INDEX_HOME`CUVS_LIB_PATH`CUVS_GPU_ID`CUVS_INDEX_NAME`CUVS_BUILD_ALGO`CUVS_INS_BATCH`CUVS_GRAPH_DEGREE`CUVS_INT_GRAPH_DEGREE`CUVS_NN_DESCENT_NITER`CUVS_OMP_THREADS`CUVS_OMP_PLACES`CUVS_OMP_PROC_BIND;
.comp.tiers:`symbol$();
.comp.version:"0.1.0";
.comp.core:"1.0.0";
.comp.modules:`kx.cuvs`kx.gpu;

// ---- contract (ADDONS.md) ----------------------------------------------------------------------------
// "Designated" = the HDBs that serve the GPU index: the core HDB when the stack has no worker HDBs, else the
// first CUVS_HDB_COUNT of the vector worker HDBs. (The lambdas below go with ticket 07.)

// Settings (component.env keeps a copy for launch.sh). Attaching the component is the opt-in, so CUVS_ENABLE
// is 1. Only the designated HDBs (-cuvsServe 1) load kx.cuvs and hold the CAGRA graph in VRAM, one copy per
// serving process on CUVS_GPU_ID: raise CUVS_HDB_COUNT only with one GPU per server.
.comp.defaults[`CUVS_ENABLE]:"1";
.comp.defaults[`CUVS_HDB_COUNT]:"1";
// The persisted CAGRA artifact: a sibling of HDB_DIR, never inside it (the HDB's \l parses any stray file)
.comp.defaults[`CAGRA_INDEX_HOME]:{[] d:.res.env`HDB_DIR; d:$["/"~last d;-1_d;d]; ((last where d="/")#d),"/cagra"};
// The directory holding libcuvs.so, never an exported LD_LIBRARY_PATH: only the designated HDBs get it.
// Empty = probe the usual Miniforge locations (CUVS_LIB_DIR below).
.comp.defaults[`CUVS_LIB_PATH]:"";
.comp.defaults[`CUVS_GPU_ID]:"0";
.comp.defaults[`CUVS_INDEX_NAME]:"cagra0";           // the selectable index name
.comp.defaults[`CUVS_BUILD_ALGO]:"IVF_PQ";           // IVF_PQ | nn_descent
.comp.defaults[`CUVS_INS_BATCH]:"250000";            // insert chunk: the first insert builds, the rest extend
// Graph-build tuning, 0 = cuVS default (the knobs tests/vbench/bench-cagra.q sweeps)
.comp.defaults[`CUVS_GRAPH_DEGREE]:"0";
.comp.defaults[`CUVS_INT_GRAPH_DEGREE]:"0";
.comp.defaults[`CUVS_NN_DESCENT_NITER]:"0";          // nn_descent only
// OpenMP pinning for the designated HDB's CPU-side build work (that q only)
.comp.defaults[`CUVS_OMP_THREADS]:"8";
.comp.defaults[`CUVS_OMP_PLACES]:"cores";
.comp.defaults[`CUVS_OMP_PROC_BIND]:"spread";
// Search-time settings (CUVS_SEARCH_ITOPK_SIZE, CUVS_SEARCH_ALGO, ...) are read by src/hdb-gpu-ext.q when set.
// libcuvs: CUVS_LIB_PATH wins (even without libcuvs.so in it); else the first usual location holding it; else "".
.comp.defaults[`CUVS_LIB_DIR]:{[]
  if[count p:.res.env`CUVS_LIB_PATH; :p];
  h:.res.env`HOME;
  c:(h,"/miniforge3/lib";"/opt/conda/lib";"/opt/miniforge3/lib";"/opt/kx/cuvs-libs";h,"/.kx/mod/kx/cuvs/lib");
  f:c where {0<=@[hcount;`$":",x,"/libcuvs.so";-1]} each c; $[count f;first f;""]};

// The vector HDBs, as dual-mode defines them (VECTOR_HDB_COUNT unset/empty = all workers)
.gpu.vec:{[s]
  w:select from s where role=`HDB_N;
  c:.res.env`VECTOR_HDB_COUNT; n:$[0=count c;0W;"J"$c];
  $[count w; exec name from w where index<n; exec name from s where role=`HDB]};
// comp_gpu_i_designated: CUVS_HDB_COUNT defaults to 1 (empty counts as unset, ${CUVS_HDB_COUNT:-1}).
.gpu.designated:{[s]
  w:select from s where role=`HDB_N;
  c:.res.env`CUVS_HDB_COUNT; n:$[0=count c;1;"J"$c];
  $[count w; (.gpu.vec s) inter exec name from w where index<n; exec name from s where role=`HDB]};
.gpu.isDesignated:{[i;s] i[`name] in .gpu.designated s};

.gpu.hasLib:{[i;s] .gpu.isDesignated[i;s] and 0<count .res.env`CUVS_LIB_DIR};
// printf 'LD_LIBRARY_PATH=%s' "$d${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
.gpu.ldEnv:{[i;s] e:.res.env`LD_LIBRARY_PATH; (enlist `LD_LIBRARY_PATH)!enlist (.res.env`CUVS_LIB_DIR),$[count e;":",e;""]};

// hdb-gpu-ext.q on every HDB stays inert unless -buildIndex 1, -cuvsServe 1 and CUVS_ENABLE=1 all hold.
// The designated HDBs get -cuvsServe 1, OpenMP pinning, one GPU on a GPU node, and the libcuvs path.
.comp.extend:flip `role`load`args`env`when`resources`placement!flip (
  (`GW;        enlist "components/gpu/src/api-ext.q";     (); (); `; (); ());
  (`QR;        enlist "components/gpu/src/qr-ext.q";      (); (); `; (); ());
  (`QP_N;      enlist "components/gpu/src/qp-ext.q";      (); (); `; (); ());
  (`HDB`HDB_N; enlist "components/gpu/src/hdb-gpu-ext.q"; (); (); `; (); ());
  (`HDB`HDB_N; (); ("-cuvsServe";"1");
    `OMP_NUM_THREADS`OMP_PLACES`OMP_PROC_BIND!("$CUVS_OMP_THREADS";"$CUVS_OMP_PLACES";"$CUVS_OMP_PROC_BIND");
    .gpu.isDesignated;
    (enlist `limits)!enlist (enlist `$"nvidia.com/gpu")!enlist 1;
    (enlist `nodeSelector)!enlist (enlist `accelerator)!enlist "nvidia");
  (`HDB`HDB_N; (); (); .gpu.ldEnv; .gpu.hasLib; (); ()));
