{ lib, colors, variant, kitty }:

let
  inherit (colors) background backgroundHighlight body emphasis secondary;
  inherit (colors) contrast selected accent;

  # Keep ANSI positions identical in both terminals, including bright black.
  ansiNames = [
    "black"
    "red"
    "green"
    "yellow"
    "blue"
    "magenta"
    "cyan"
    "white"
  ];
  ansi = builtins.listToAttrs (lib.imap0
    (index: name: {
      name = "terminal.ansi.${name}";
      value = kitty."color${toString index}";
    })
    (ansiNames ++ map (name: "bright_${name}") ansiNames));

  # Zed uses flat dotted keys for UI colors, but objects for syntax tokens.
  tokens = color: names: lib.genAttrs names (_: { inherit color; });
  syntax =
    tokens body [
      "embedded"
      "emphasis"
      "enum"
      "hint"
      "label"
      "link_uri"
      "namespace"
      "preproc"
      "primary"
      "selector"
      "selector.pseudo"
      "tag"
      "text.literal"
      "variable"
      "variable.parameter"
      "variant"
      "punctuation"
      "punctuation.bracket"
      "punctuation.delimiter"
      "punctuation.list_marker"
      "punctuation.markup"
      "punctuation.special"
    ]
    // tokens colors.green [ "diff.plus" ]
    // tokens colors.red [ "diff.minus" ]
    // tokens secondary [ "comment" "comment.doc" ]
    // tokens colors.orange [ "boolean" "constant" ]
    // tokens colors.magenta [ "number" ]
    // tokens colors.yellow [ "attribute" "constructor" "type" ]
    // tokens colors.blue [ "function" "property" ]
    // tokens colors.green [ "keyword" "operator" ]
    // tokens colors.cyan [
      "string"
      "string.escape"
      "string.regex"
      "string.special"
      "string.special.symbol"
    ]
    // {
      "emphasis.strong" = { color = emphasis; font_weight = 700; };
      title = { color = emphasis; font_weight = 700; };
      link_text = { color = emphasis; font_style = "italic"; };
      predictive = { color = emphasis; font_style = "italic"; };
    };
in
{
  name = "Solarized Classic";
  appearance = variant;
  style = ansi // {
    inherit syntax;
    text = emphasis;
    "text.muted" = body;
    "text.placeholder" = secondary;
    "text.disabled" = secondary;
    "text.accent" = accent;
    icon = emphasis;
    "icon.muted" = body;
    "icon.accent" = accent;
    border = selected;
    "border.variant" = background;
    "border.focused" = accent;
    "border.selected" = accent;

    background = backgroundHighlight;
    "surface.background" = backgroundHighlight;
    "elevated_surface.background" = backgroundHighlight;
    "panel.background" = backgroundHighlight;
    "panel.focused_border" = accent;
    "status_bar.background" = backgroundHighlight;
    "title_bar.background" = backgroundHighlight;
    "title_bar.inactive_background" = backgroundHighlight;
    "toolbar.background" = background;
    "tab_bar.background" = backgroundHighlight;
    "tab.inactive_background" = backgroundHighlight;
    "tab.active_background" = selected;
    "element.background" = backgroundHighlight;
    "element.hover" = selected;
    "element.active" = selected;
    "element.selected" = selected;
    "ghost_element.hover" = selected;
    "ghost_element.active" = selected;
    "ghost_element.selected" = selected;

    "editor.background" = background;
    "editor.foreground" = body;
    "editor.gutter.background" = background;
    "editor.subheader.background" = backgroundHighlight;
    "editor.active_line.background" = backgroundHighlight;
    "editor.highlighted_line.background" = selected;
    "editor.line_number" = secondary;
    "editor.active_line_number" = contrast;
    "editor.indent_guide" = "${body}33";
    "editor.indent_guide_active" = "${body}80";
    "search.match_background" = "${colors.blue}55";
    players = [
      {
        cursor = colors.green;
        background = colors.green;
        selection = selected;
      }
    ];

    # Tint changed lines with the same accents as their gutter markers.
    created = colors.green;
    "created.background" = "${colors.green}26";
    deleted = colors.red;
    "deleted.background" = "${colors.red}26";
    modified = colors.yellow;
    error = colors.red;
    warning = colors.yellow;
    success = colors.green;
    info = colors.blue;
    "terminal.background" = background;
    "terminal.foreground" = body;
  };
}
