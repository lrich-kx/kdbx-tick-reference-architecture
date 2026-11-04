// gpu-runtime fixture: a reusable capability, no processes. Any role carrying capability
// `gpu-runtime gets the OpenMP pinning env (as components/gpu's comp_gpu_core_env) and, for
// container renderers, a GPU resource request, placement and image.
.res.ext `select`env`set!(
  (enlist `capability)!enlist `$"gpu-runtime";
  `OMP_NUM_THREADS`OMP_PLACES`OMP_PROC_BIND!("$GPU_OMP_THREADS";"$GPU_OMP_PLACES";"$GPU_OMP_PROC_BIND");
  `resources`placement`image!(
    (enlist `limits)!enlist (enlist `$"nvidia.com/gpu")!enlist 1;   // k8s-shaped, as the helm renderer reads it
    (enlist `nodeSelector)!enlist ((enlist `accelerator)!enlist "nvidia");
    "$GPU_IMAGE"));
