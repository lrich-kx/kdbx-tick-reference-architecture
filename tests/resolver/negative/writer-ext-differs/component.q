// an extension that makes another role a writer of HDB_DIR, which the core RDB writes with other code
.comp.core:"1.0.0";
.comp.roles:flip `name`script`port!flip enlist (`W2;"core/src/tick.q";"5904");
.comp.extend:flip `role`load`writes!flip enlist (`W2;enlist .comp.dir,"/saver.q";enlist `HDB_DIR);
