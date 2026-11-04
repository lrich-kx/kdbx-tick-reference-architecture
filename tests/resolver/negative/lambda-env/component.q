// A function computing an extension's env: refused, compute it in .comp.defaults and write "$SETTING".
.comp.name:`$"lambda-env"; .comp.core:"1.0.0";
.comp.extend:flip `role`env!flip enlist (`HDB; {[i;s] (enlist `LD_LIBRARY_PATH)!enlist "/opt/lib"});
