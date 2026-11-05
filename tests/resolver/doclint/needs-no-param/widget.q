// @kind script
// @name tests/resolver/doclint/needs-no-param/widget.q
// @fileoverview A widget maker, for doclint's cases.
// @needs gateway
// @param -widgetDir {string} where widgets are kept
// @param -tpPort {long} the tickerplant's port
// @needs tickerplant
// @param [-tpHost] {string} the tickerplant's host
// @capability widget makes widgets
// @see core/src/tick.q

CLI_ARGS:.Q.opt .z.x;
d:first CLI_ARGS`widgetDir; p:first CLI_ARGS`tpPort; h:.cli.host`tpHost;
