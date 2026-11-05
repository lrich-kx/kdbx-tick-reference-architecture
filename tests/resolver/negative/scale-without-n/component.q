// scaled, but not named X_N
.comp.core:"1.0.0";
.comp.roles:flip `name`script`port`scale!flip enlist (`WORKER;"core/src/tick.q";(`PARALLEL_PORT_RANGE_START;3;0);`RA_SCALE);
