{ lib }:

let
  # Codex replaces the entire binding list. Keep US keys alongside Russian
  # keys in the same physical positions, including after an operator.
  moves = {
    left = [ "h" "р" "left" ];
    down = [ "j" "о" "down" ];
    up = [ "k" "л" "up" ];
    right = [ "l" "д" "right" ];
    word_forward = [ "w" "ц" ];
    word_backward = [ "b" "и" ];
    word_end = [ "e" "у" ];
    line_end = [ "$" "shift-$" ";" "shift-;" ];
  };
  motions = {
    find_forward = [ "f" "а" ];
    find_backward = [ "shift-f" "shift-а" ];
    till_forward = [ "t" "е" ];
    till_backward = [ "shift-t" "shift-е" ];
    jump_top = [ "g g" "п п" ];
    jump_bottom = [ "shift-g" "shift-п" ];
  };
  prefixActions = prefix: lib.mapAttrs'
    (action: keys: lib.nameValuePair (prefix + action) keys);

  keymap = {
    vim_normal = prefixActions "move_" moves // motions // {
      # Codex 0.179 cannot parse the built-in Insert key in a custom list.
      enter_insert = [ "i" "ш" ];
      insert_line_start = [ "shift-i" "shift-ш" ];
      append_after_cursor = [ "a" "ф" ];
      append_line_end = [ "shift-a" "shift-ф" ];
      open_line_below = [ "o" "щ" ];
      open_line_above = [ "shift-o" "shift-щ" ];
      enter_replace_mode = [ "shift-r" "shift-к" ];
      replace_char = [ "r" "к" ];
      delete_char = [ "x" "ч" ];
      delete_char_backward = [ "shift-x" "shift-ч" ];
      substitute_char = [ "s" "ы" ];
      substitute_line = [ "shift-s" "shift-ы" ];
      start_delete_operator = [ "d" "в" ];
      start_change_operator = [ "c" "с" ];
      start_yank_operator = [ "y" "н" ];
      delete_to_line_end = [ "shift-d" "shift-в" ];
      change_to_line_end = [ "shift-c" "shift-с" ];
      yank_line = [ "shift-y" "shift-н" ];
      paste_after = [ "p" "з" ];
      paste_before = [ "shift-p" "shift-з" ];
      undo = [ "u" "г" ];
      redo = [ "ctrl-r" "ctrl-к" ];
      repeat_last_change = [ "." "ю" ];
    };
    vim_operator = prefixActions "motion_" (moves // motions) // {
      delete_line = [ "d" "в" ];
      yank_line = [ "y" "н" ];
      select_inner_text_object = [ "i" "ш" ];
      select_around_text_object = [ "a" "ф" ];
    };
    vim_text_object = {
      word = [ "w" "ц" ];
      big_word = [ "shift-w" "shift-ц" ];
      parentheses = [ "(" "shift-(" ")" "shift-)" "b" "и" ];
      brackets = [ "[" "]" "х" "ъ" ];
      braces = [
        "{"
        "shift-{"
        "}"
        "shift-}"
        "shift-b"
        "shift-и"
        "shift-х"
        "shift-ъ"
      ];
      single_quote = [ "'" "э" ];
      double_quote = [ "\"" "shift-\"" "shift-э" ];
      backtick = [ "`" "ё" ];
    };
    vim_search = {
      next = [ "n" "т" ];
      previous = [ "shift-n" "shift-т" ];
    };
  };
in
lib.concatStringsSep "\n" (lib.mapAttrsToList
  (context: bindings: ''
    [tui.keymap.${context}]
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList
      (action: keys: "${action} = ${builtins.toJSON keys}") bindings)}
  '')
  keymap)
