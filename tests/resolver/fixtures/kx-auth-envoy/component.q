// kx-auth-envoy fixture: the kx-auth Envoy-gateway demo's q side, as an out-of-repo component. One extension
// of the GW: an auth file loaded after the RA's gateway (at .ra.extend[], after the GW has set its handlers),
// with the module mounts and the healthcheck the GW needs. Envoy and Keycloak are not q processes: the demo
// runs them from its own Compose file, which includes the rendered project. Only auth-ext.q is a stub.
//
// --nocompile: the real auth-ext.q applies its requirements table to the GW's analytics itself.
// expose `loopback: the demo's CLI checks assert identity over raw qIPC from the host; a deployment says `internal.
.comp.name:`$"kx-auth-envoy";
.comp.core:"2.0.0";
.comp.extend:flip `role`load`args`env`expose`ready`mounts!flip enlist (
  `GW;
  enlist .comp.dir,"/auth-ext.q";
  enlist "--nocompile";
  `DEMO_USERPASS`HEALTHCHECK_CREDS_FILE!("$DEMO_USERPASS";"$HEALTHCHECK_CREDS_FILE");
  `loopback;
  (`cmd;"q $KX_AUTH_ENVOY_DIR/q-scripts/healthcheck.q -q");
  ("$KX_AUTH_MODULES/auth=/opt/kx/mod/kx/auth";
   "$KX_AUTH_MODULES/rbac=/opt/kx/mod/kx/rbac";
   "$KX_AUTH_ENVOY_DIR/q-scripts:rw"));
// Defaults mirror the real add-on's. The modules are stubs here; the real add-on points at kx-auth's.
.comp.defaults:`KX_AUTH_ENVOY_DIR`DEMO_USERPASS`HEALTHCHECK_CREDS_FILE`KX_AUTH_MODULES!(
  .comp.dir; "$KX_AUTH_ENVOY_DIR/.run/userpass"; "$KX_AUTH_ENVOY_DIR/.run/healthcheck.creds"; "$KX_AUTH_ENVOY_DIR/modules/kx");
