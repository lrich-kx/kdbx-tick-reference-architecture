// gpu-rte-dup fixture: the gpu-rte fixture, plus its own GPU request on RTE_GPU. gpu-runtime already sets
// RTE_GPU's resources, so the resolver must refuse: two extensions may not change one column of one instance.
.comp.name:`$"gpu-rte-dup";
.comp.core:"1.0.0";
.comp.roles:flip `name`script`port`args!flip enlist
  (`RTE_GPU; "core/src/rte.q"; `RTE_GPU_PORT; ("-schemaDir";"$SCHEMA_DIR";"-enrichFile";.comp.dir,"/enrich-gpu.q"));
.comp.needs:flip `role`arg`provides!flip enlist (`RTE_GPU; "-tpPort"; `tickerplant);
.comp.extend:flip `role`resources!flip enlist (`RTE_GPU; (enlist `limits)!enlist (enlist `$"nvidia.com/gpu")!enlist 2);
.comp.defaults:`RTE_GPU_PORT`GPU_RUNTIME_ROLES!("5030";"RTE_GPU");
