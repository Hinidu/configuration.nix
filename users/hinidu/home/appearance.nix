{ osConfig, pkgs, ... }:

let
  inherit (osConfig.solarized) colors variant;
  inherit (colors) contrast selected accent;

  # Preserve the toolkit's warning colors and suggested actions.
  button = "button:not(.destructive-action):not(.suggested-action)";
  widgets = ''
    window.background, headerbar, actionbar, .sidebar, .sidebar row,
    .sidebar list, placessidebar, .dialog-action-area {
      background: ${colors.backgroundHighlight};
      color: ${colors.emphasis};
      border-color: ${colors.background};
    }
    .view, treeview, list, entry, textview text {
      background: ${colors.background};
      color: ${colors.emphasis};
      border-color: ${colors.secondary};
    }
    headerbar .title { color: ${contrast}; }
    ${button} {
      background: ${colors.backgroundHighlight};
      color: ${contrast};
      border-color: ${colors.secondary};
      border-radius: 6px;
      box-shadow: none;
      text-shadow: none;
    }
    ${button}:hover,
    .view:hover, .sidebar row:hover {
      background: ${selected};
    }
    ${button}:checked,
    .sidebar row:selected, treeview header ${button},
    columnview header ${button} {
      background: ${colors.background};
      color: ${accent};
      font-weight: normal;
    }
    .view:selected, .view row:selected, list row:selected {
      background: ${selected};
      color: ${contrast};
    }
    button.suggested-action, button.default:not(.destructive-action),
    selection {
      background: ${accent};
      color: ${colors.background};
      border-color: ${accent};
      text-shadow: none;
    }
    separator, scrollbar, scrollbar trough {
      background: ${colors.backgroundHighlight};
    }
    scrollbar slider { background: ${colors.secondary}; }
  '';
in
{
  home.pointerCursor = {
    enable = true;
    name = "volantes_cursors";
    package = pkgs.volantes-cursors;
    size = osConfig.display.pixels 20.5;
    gtk.enable = true;
    x11.enable = true;
  };

  gtk = {
    enable = true;
    gtk2.enable = false;
    colorScheme = variant;
    iconTheme = {
      name = if variant == "dark" then "Papirus-Dark" else "Papirus-Light";
      package = pkgs.papirus-icon-theme;
    };
    gtk3 = {
      extraConfig.gtk-dialogs-use-header = true;
      extraCss = ''
        @define-color theme_bg_color ${colors.backgroundHighlight};
        @define-color theme_base_color ${colors.background};
        @define-color theme_fg_color ${colors.emphasis};
        @define-color theme_text_color ${colors.emphasis};
        @define-color theme_selected_bg_color ${selected};
        @define-color theme_selected_fg_color ${contrast};
      '' + widgets;
    };
    # GTK 4 expects an enum name here. Home Manager writes a number.
    gtk4.extraConfig.gtk-interface-color-scheme = variant;
    gtk4.extraCss = ''
      filechooser placessidebar { min-width: 13em; }
      :root {
        --window-bg-color: ${colors.backgroundHighlight};
        --window-fg-color: ${colors.emphasis};
        --view-bg-color: ${colors.background};
        --view-fg-color: ${colors.emphasis};
        --accent-bg-color: ${accent};
        --accent-fg-color: ${colors.background};
        --accent-color: ${accent};
      }
    '' + widgets;
  };

  # Use GTK file dialogs and selection colors where Qt supports them.
  qt = {
    enable = true;
    platformTheme.name = "gtk3";
  };
}
