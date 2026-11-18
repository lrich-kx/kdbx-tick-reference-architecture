// a role reads a shared directory that no instance in the stack writes
.comp.core:"2.0.0";
.comp.defaults:(enlist `LONE_DIR)!enlist "/tmp/lone";
.comp.roles:flip `name`script`port`reads!flip enlist (`R4;"core/src/tick.q";"5906";enlist `LONE_DIR);
