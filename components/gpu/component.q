// components/gpu/component.q — manifest (pure data, one definition per line)
//
// GPU acceleration: a GPU-resident CAGRA dense index (kx.cuvs) as a second selectable backend
// beside dual-mode's HNSW — callers pick it purely by index name (`cagra0) through the same
// .api.searchVec — served only by designated HDBs (-cuvsServe 1), built once and persisted to
// CAGRA_DIR, loaded lazily into VRAM; plus kx.gpu benchmarks of structured analytics
// (cpu-vs-gpu/, gpu-benchmark.q) that need only the core. No new process.
.comp.name:`gpu;
.comp.requires:enlist `$"dual-mode";
.comp.version:"0.1.0";
.comp.core:"2.0.0";
.comp.modules:`kx.cuvs`kx.gpu;

// ---- contract (ADDONS.md) ----------------------------------------------------------------------------
// "Designated" = the HDBs that serve the GPU index (GPU_DESIGNATED_HDBS, computed below): the core HDB when
// the stack has no worker HDBs, else the first CUVS_HDB_COUNT of dual-mode's vector HDBs.

// Settings. Attaching the component is the opt-in, so CUVS_ENABLE
// is 1. Only the designated HDBs (-cuvsServe 1) load kx.cuvs and hold the CAGRA graph in VRAM, one copy per
// serving process on CUVS_GPU_ID: raise CUVS_HDB_COUNT only with one GPU per server.
.comp.defaults[`CUVS_ENABLE]:"1";
.comp.defaults[`CUVS_HDB_COUNT]:"1";
// The persisted CAGRA artifact: a sibling of HDB_DIR, never inside it (the HDB's \l parses any stray file)
.comp.defaults[`CAGRA_DIR]:{[] d:.res.env`HDB_DIR; d:$["/"~last d;-1_d;d]; ((last where d="/")#d),"/cagra"};
// The designated HDBs' image: the RA's app-cuvs target (core/scripts/render/docker), FROM kdbx-q-cuvs, which
// carries kx.cuvs and the cuVS runtime on its library path. Pin a registry tag here for a cluster.
.comp.defaults[`GPU_IMAGE]:"kdbx-ra:app-cuvs";
// Bash runner only: the directory holding libcuvs.so (a Miniforge lib/), never an exported LD_LIBRARY_PATH:
// only the designated HDBs get it. Empty (and in a container, whose image has it) = add nothing.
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

// The designated HDBs' names, space-separated (dual-mode's DM_SCALED and DM_VECTOR_HDBS are computed first)
.comp.defaults[`GPU_DESIGNATED_HDBS]:{[]
  if[not (1#"1")~.res.env`DM_SCALED; :"HDB"];
  c:.res.env`CUVS_HDB_COUNT; n:$[count c;0^"J"$c;1];
  " " sv n sublist {x where 0<count each x} " " vs .res.env`DM_VECTOR_HDBS};
// The designated HDBs' LD_LIBRARY_PATH: libcuvs first, then the caller's (bash: $d${LD_LIBRARY_PATH:+:...})
.comp.defaults[`GPU_LD_LIBRARY_PATH]:{[] d:.res.env`CUVS_LIB_PATH; e:.res.env`LD_LIBRARY_PATH; $[count d;d,$[count e;":",e;""];""]};

// hdb-gpu-ext.q on every HDB stays inert unless -buildIndex 1, -cuvsServe 1 and CUVS_ENABLE=1 all hold.
// The designated HDBs get -cuvsServe 1, OpenMP pinning, one GPU on a GPU node, the cuVS image, and (bash runner,
// when set) the libcuvs path. Every designated HDB writes CAGRA_DIR: the one that is also the vector writer builds
// and persists the graph, and they all run the same code (hdb-gpu-ext.q), which decides which.
.comp.extend:flip `role`load`args`env`when`writes`resources`placement`image!flip (
  (`GW;        enlist "components/gpu/src/api-ext.q";     (); (); `; `symbol$(); (); (); "");
  (`QR;        enlist "components/gpu/src/qr-ext.q";      (); (); `; `symbol$(); (); (); "");
  (`QP_N;      enlist "components/gpu/src/qp-ext.q";      (); (); `; `symbol$(); (); (); "");
  (`HDB`HDB_N; enlist "components/gpu/src/hdb-gpu-ext.q"; (); (); `; `symbol$(); (); (); "");
  ("$GPU_DESIGNATED_HDBS"; (); ("-cuvsServe";"1");
    `OMP_NUM_THREADS`OMP_PLACES`OMP_PROC_BIND!("$CUVS_OMP_THREADS";"$CUVS_OMP_PLACES";"$CUVS_OMP_PROC_BIND");
    `;
    enlist `CAGRA_DIR;
    (enlist `limits)!enlist (enlist `$"nvidia.com/gpu")!enlist 1;
    (enlist `nodeSelector)!enlist (enlist `accelerator)!enlist "nvidia";
    "$GPU_IMAGE");
  ("$GPU_DESIGNATED_HDBS"; (); (); (enlist `LD_LIBRARY_PATH)!enlist "$GPU_LD_LIBRARY_PATH"; `CUVS_LIB_PATH; `symbol$(); (); (); ""));
