// gpu-runtime fixture: a reusable GPU runtime, no processes. It extends the instances named in the setting
// GPU_RUNTIME_ROLES with the OpenMP pinning env (as components/gpu's comp_gpu_core_env) and, for container
// renderers, a GPU resource request and placement. A component with a GPU role names it in that setting.
.comp.name:`$"gpu-runtime";
.comp.core:"1.0.0";
.comp.extend:flip `role`env`resources`placement!flip enlist (
  "$GPU_RUNTIME_ROLES";
  `OMP_NUM_THREADS`OMP_PLACES`OMP_PROC_BIND!("$GPU_OMP_THREADS";"$GPU_OMP_PLACES";"$GPU_OMP_PROC_BIND");
  (enlist `limits)!enlist (enlist `$"nvidia.com/gpu")!enlist 1;     // k8s-shaped, as the helm renderer reads it
  (enlist `nodeSelector)!enlist (enlist `accelerator)!enlist "nvidia");
.comp.defaults:`GPU_OMP_THREADS`GPU_OMP_PLACES`GPU_OMP_PROC_BIND!("8";"cores";"spread");
