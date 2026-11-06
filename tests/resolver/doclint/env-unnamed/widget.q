// @kind script
// @name tests/resolver/doclint/env-unnamed/widget.q
// @fileoverview A widget maker, for doclint's cases: it reads WIDGET_COLOUR, but its header has no @env for it.
// @param -widgetDir {string} where widgets are kept
// @capability widget makes widgets

CLI_ARGS:.Q.opt .z.x;
d:first CLI_ARGS`widgetDir; c:getenv`WIDGET_COLOUR;
