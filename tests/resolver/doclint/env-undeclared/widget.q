// @kind script
// @name tests/resolver/doclint/env-undeclared/widget.q
// @fileoverview A widget maker, for doclint's cases: its @env names a setting no component declares.
// @param -widgetDir {string} where widgets are kept
// @env WIDGET_SHADE the shade of every widget
// @capability widget makes widgets

CLI_ARGS:.Q.opt .z.x;
d:first CLI_ARGS`widgetDir;
