// gpu-rte fixture: one more instance of the core RTE role script, publishing a vector table. Needs the
// gpu-runtime fixture loaded too (-extra lists both); its component.env names RTE_GPU in GPU_RUNTIME_ROLES.
// No dual-mode dependency.
.comp.name:`$"gpu-rte";
.comp.core:"1.0.0";
.comp.roles:flip `name`script`port`args!flip enlist
  (`RTE_GPU; "core/src/rte.q"; `RTE_GPU_PORT; ("-schemaDir";"$SCHEMA_DIR";"-enrichFile";.comp.dir,"/enrich-gpu.q"));
.comp.needs:flip `role`arg`provides!flip enlist (`RTE_GPU; "-tpPort"; `tickerplant);
