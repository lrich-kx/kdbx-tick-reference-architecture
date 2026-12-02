// @kind script
// @name tests/resolver/doclint/needs-two-flows/widget.q
// @fileoverview A widget maker, for doclint's cases.
// @param -widgetDir {string} where widgets are kept
// @param -tpPort {long} the tickerplant's port
// @needs tickerplant push register
// @param [-tpHost] {string} the tickerplant's host
// @capability widget makes widgets
// @see core/src/tick.q

CLI_ARGS:.Q.opt .z.x;
d:first CLI_ARGS`widgetDir; p:first CLI_ARGS`tpPort; h:.cli.host`tpHost;
