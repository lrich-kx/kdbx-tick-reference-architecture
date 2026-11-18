// gpu-rte fixture: one more instance of the core RTE role script, publishing a vector table. Needs the
// gpu-runtime fixture loaded too (-extra lists both); its defaults name RTE_GPU in GPU_RUNTIME_ROLES.
// No dual-mode dependency.
.comp.name:`$"gpu-rte";
.comp.core:"2.0.0";
.comp.roles:flip `name`script`port`args!flip enlist
  (`RTE_GPU; "core/src/rte.q"; `RTE_GPU_PORT; ("-schemaDir";"$SCHEMA_DIR";"-enrichFile";.comp.dir,"/enrich-gpu.q"));
.comp.defaults:`RTE_GPU_PORT`GPU_RUNTIME_ROLES!("5030";"RTE_GPU");
