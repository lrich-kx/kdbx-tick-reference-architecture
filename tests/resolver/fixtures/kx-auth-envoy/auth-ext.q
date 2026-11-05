// @kind extension
// @name tests/resolver/fixtures/kx-auth-envoy/auth-ext.q
// @fileoverview A stub of the kx-auth Envoy-gateway demo's gateway extension, which adds authentication
// and authorisation to the gateway. It does nothing: the fixture exercises the resolver's extension
// contract.

/ STUB of the real kx-auth envoy-gateway demo's GW extension. The real one, in the GW process, after the RA's
/ gateway has loaded its analytics and set its handlers:
/   - loads kx.auth and kx.rbac and configures the grant store;
/   - sets .z.pw from the user:md5 file named by DEMO_USERPASS (HTTP Basic and qIPC alike);
/   - applies a requirements table (function, action, resource): each function is rebound to check
/     .kx.auth.authorize[action;resource] first;
/   - calls .kx.auth.activate[] (gw.q sets .z.pc without composing).
/ Nothing is executed here; the fixture exists to exercise the resolver's extension contract.
