/ STUB of the real kx-auth envoy-gateway demo's q-scripts/gw.q wrapper. The real one, in the GW process:
/   - loads kx.auth, kx.rbac, kx.aimeta (assigning .kx.auth / .kx.rbac globals) and configures the grant store;
/   - sets .z.pw from the user:md5 file named by DEMO_USERPASS (HTTP Basic and qIPC alike);
/   - calls .kx.auth.activate[] AFTER the reference gw.q (gw.q sets .z.pc without composing);
/   - maps proxy/operator/analyst logins to groups with .kx.auth.setLoginGroups;
/   - arms activatePerimeter[] so raw qIPC on the GW port is closed by a grant.
/ Nothing is executed here; the fixture exists to exercise the resolver's extension contract.
