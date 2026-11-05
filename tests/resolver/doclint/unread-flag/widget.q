// @kind script
// @name tests/resolver/doclint/unread-flag/widget.q
// @fileoverview A widget maker, for doclint's cases.
// @param -widgetDir {string} where widgets are kept
// @param -tpPort {long} the tickerplant's port
// @needs tickerplant
// @param [-tpHost] {string} the tickerplant's host
// @param [-size] {long} the widget size
// @capability widget makes widgets

CLI_ARGS:.Q.opt .z.x;
d:first CLI_ARGS`widgetDir; p:first CLI_ARGS`tpPort; h:.cli.host`tpHost;
