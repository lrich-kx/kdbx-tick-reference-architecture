// components/gpu/roles.q — the cuVS/CAGRA backend as contributions (tests/resolver/FORMAT.md).
// Transcribed from components/gpu/scripts/hooks.sh and scripts/cuvs-env.sh.
//
// "Designated" = the hdb-stores that serve the GPU index: the core HDB when the stack has no worker
// HDBs, else the first CUVS_HDB_COUNT of the vector worker HDBs. One predicate, no component test.

// component.env's default is shell ($(dirname "${HDB_DIR%/}")/cagra): the same rule in q
.res.default[`CAGRA_INDEX_HOME;{[] d:.res.env`HDB_DIR; d:$["/"~last d;-1_d;d]; ((last where d="/")#d),"/cagra"}];

// ---- the vector HDBs, as dual-mode defines them (VECTOR_HDB_COUNT unset/empty = all workers) -----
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

// ---- libcuvs location: cuvs_lib_dir / cuvs_ld_assign, reproduced against the filesystem ----------
// CUVS_LIB_PATH wins (even without libcuvs.so in it); else the first usual conda location holding
// libcuvs.so; else none (empty string), and then no LD_LIBRARY_PATH is emitted.
.gpu.libdir:{[]
  p:.res.env`CUVS_LIB_PATH;
  if[count p; :p];
  h:.res.env`HOME;
  c:(h,"/miniforge3/lib";"/opt/conda/lib";"/opt/miniforge3/lib";"/opt/kx/cuvs-libs";h,"/.kx/mod/kx/cuvs/lib");
  f:c where {0<=@[hcount;`$":",x,"/libcuvs.so";-1]} each c;
  $[count f; first f; ""]};
.gpu.hasLib:{[i;s] .gpu.isDesignated[i;s] and 0<count .gpu.libdir[]};
// printf 'LD_LIBRARY_PATH=%s' "$d${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
.gpu.ldEnv:{[i;s]
  e:.res.env`LD_LIBRARY_PATH;
  (enlist `LD_LIBRARY_PATH)!enlist .gpu.libdir[],$[count e;":",e;""]};

// ---- extension files (ra_add_ext) ---------------------------------------------------------------
.res.ext `select`files!((enlist `role)!enlist `GW; enlist "components/gpu/src/api-ext.q");
.res.ext `select`files!((enlist `role)!enlist `QR; enlist "components/gpu/src/qr-ext.q");
.res.ext `select`files!((enlist `role)!enlist `QP_N; enlist "components/gpu/src/qp-ext.q");
// hdb-gpu-ext.q on every hdb-store: the core HDB always, every HDB_i when scaled. It stays inert
// unless -buildIndex 1, -cuvsServe 1 and CUVS_ENABLE=1 all hold.
.res.ext `select`files!((enlist `provides)!enlist `$"hdb-store"; enlist "components/gpu/src/hdb-gpu-ext.q");

// ---- the designated HDBs: -cuvsServe 1, OpenMP pinning, libcuvs path, and what a renderer needs ---
.res.ext `select`when`args!(
  (enlist `provides)!enlist `$"hdb-store"; .gpu.isDesignated; ("-cuvsServe";"1"));
.res.ext `select`when`env!(
  (enlist `provides)!enlist `$"hdb-store"; .gpu.isDesignated;
  `OMP_NUM_THREADS`OMP_PLACES`OMP_PROC_BIND!("$CUVS_OMP_THREADS";"$CUVS_OMP_PLACES";"$CUVS_OMP_PROC_BIND"));
// env as a lambda {[i;s]} -> sym!string: needs the filesystem at resolve time (see report)
.res.ext `select`when`env!(
  (enlist `provides)!enlist `$"hdb-store"; .gpu.hasLib; .gpu.ldEnv);
// informational pass-through: one GPU, on a GPU node (not compared against the golden output)
.res.ext `select`when`set!(
  (enlist `provides)!enlist `$"hdb-store"; .gpu.isDesignated;
  `resources`placement!((enlist `limits)!enlist (enlist `$"nvidia.com/gpu")!enlist 1; (enlist `nodeSelector)!enlist (enlist `accelerator)!enlist "nvidia"));
