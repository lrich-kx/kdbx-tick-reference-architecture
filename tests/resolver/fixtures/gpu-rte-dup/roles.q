// gpu-rte-dup fixture: one more instance of the core RTE role script, producing `energy.
// `energy is already produced by the core RTE: the resolver must refuse (single-producer rule).
d:.res.dir;                                 // this component's own directory

.res.role `name`script`port`args`needs`produces`capabilities!(
  `RTE_GPU; "core/src/rte.q"; `RTE_GPU_PORT;
  ("-schemaDir";"$SCHEMA_DIR";"-enrichFile";d,"/enrich-gpu.q");
  enlist `arg`provides!("-tpPort";`tickerplant);
  enlist `energy; enlist `$"gpu-runtime");
