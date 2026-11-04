// gpu-rte fixture: one more instance of the core RTE role script, producing `energyVec.
// Needs the gpu-runtime fixture loaded too (-extra lists both). No dual-mode dependency.
d:.res.dir;                                 // this component's own directory

.res.role `name`script`port`args`needs`produces`capabilities!(
  `RTE_GPU; "core/src/rte.q"; `RTE_GPU_PORT;
  ("-schemaDir";"$SCHEMA_DIR";"-enrichFile";d,"/enrich-gpu.q");
  enlist `arg`provides!("-tpPort";`tickerplant);
  enlist `energyVec; enlist `$"gpu-runtime");
