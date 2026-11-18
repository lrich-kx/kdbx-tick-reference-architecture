// gw-local-target-addon fixture: attaches core/tests/fixtures/gw-local-target.q to the GW, as an add-on outside
// the components/ tree (-x core/tests/fixtures/gw-local-target-addon), so the routing test runs on the stack the
// resolver composes, with and without query-scaling.
.comp.name:`$"gw-local-target-addon";
.comp.core:"2.0.0";
.comp.extend:flip `role`load!flip enlist (`GW; enlist .comp.dir,"/../gw-local-target.q");
