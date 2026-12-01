# Test entry point: `nu tests/run.nu`. Exits non-zero when a test fails.
#
# These tests exercise keybinding generation and enable/disable on
# `$env.config` in-process. Nushell only parses keybinding events when it
# builds the line editor, which does not happen here, so event validity needs
# an interactive session.

use std/assert

const ROOT = path self ..
use ($ROOT | path join nu-autocomplete)
use ($ROOT | path join nu-autocomplete keybindings.nu) *

def ours []: list -> list { where {|kb| $kb | is-ours } }

def kb-for [mode: string, modifier: string, keycode: string]: list -> list {
    where {|kb| $kb.mode == $mode and $kb.modifier == $modifier and $kb.keycode == $keycode }
}

def user-binding [name: string, modifier: string, keycode: string, mode: any, event: record]: nothing -> record {
    {name: $name, modifier: $modifier, keycode: $keycode, mode: $mode, event: $event}
}

# --- trigger keys -----------------------------------------------------------

def "test trigger keys cover printable ASCII" [] {
    let keys = trigger-keys all
    let chars = $keys | get char | uniq | sort
    let expected = 32..126 | each {|n| char --integer $n } | sort
    assert equal $chars $expected
    # 26 lower + 26 upper + 10 digits + 32 symbols * 2 + space * 2
    assert equal ($keys | length) 128
    assert equal ($keys | get id | uniq | length) ($keys | length) "ids are unique"
}

def "test uppercase letters are bound as shift plus lowercase keycode" [] {
    let keys = trigger-keys all
    let a = $keys | where char == "A"
    assert equal ($a | length) 1
    assert equal $a.0.modifier shift
    assert equal $a.0.keycode char_a
    # A plain `none` binding for an uppercase char would never match a keypress.
    assert equal ($keys | where modifier == none and char =~ '^[A-Z]$' | length) 0
}

def "test symbols are bound with and without shift" [] {
    let keys = trigger-keys all
    for c in ["!" "_" "~" "/" "-" "'" '"' "\\" "|"] {
        let mods = $keys | where char == $c | get modifier | sort
        assert equal $mods [none shift] $"modifiers for ($c)"
    }
}

def "test space trigger set only binds space" [] {
    let keys = trigger-keys space
    assert equal ($keys | get char | uniq) [" "]
    assert equal ($keys | get modifier | sort) [none shift]
}

def "test unknown trigger set is rejected" [] {
    assert error { trigger-keys nope }
}

def "test keycode normalization" [] {
    assert equal (normalize-keycode char_u21) (normalize-keycode "char_!")
    assert equal (normalize-keycode char_A) (normalize-keycode char_a)
    assert equal (normalize-keycode space) (normalize-keycode "char_ ")
    assert equal (normalize-keycode Enter) enter
    assert equal (normalize-modifier Shift_Control) (normalize-modifier control_shift)
    assert equal (normalize-modifier None) none
}

# --- generation -------------------------------------------------------------

def "test trigger event inserts once then opens the menu" [] {
    let event = trigger-event "x"
    let insert = {edit: insertchar, value: "x"}
    assert equal $event {until: [[$insert {send: menu, name: ide_completion_menu}] $insert]}
}

def "test mark trigger event accepts the selection then inserts once" [] {
    let insert = {edit: insertchar, value: "x"}
    let unmark = {edit: moverightuntil, value: (char nul)}
    assert equal (unmark-event) $unmark
    assert equal (mark-trigger-event "x") {until: [
        [
            {until: [$unmark [$insert (mark-event)]]}
            {until: [$unmark [{until: [{send: menuaccept} {send: esc}]} $insert]]}
            {send: menu, name: nu_autocomplete_menu}
        ]
        $insert
    ]}
}

def "test mark selects a grapheme next to the cursor in place" [] {
    assert equal (mark-event) {until: [
        [{edit: moveleft, select: true} {edit: swapcursorandanchor}]
        [{edit: moveright} {edit: moveleft, select: true}]
    ]}
}

def "test nav event switches to the selecting menu before moving" [] {
    let prev = {send: none}
    let swap = {edit: swapcursorandanchor}
    assert equal (nav-event {send: menuprevious} $prev) {until: [
        [
            {until: [$swap [{send: esc} (mark-event)]]}
            {until: [{send: menu, name: ide_completion_menu} [$swap {send: menuprevious}]]}
            {send: menu, name: nu_autocomplete_menu}
        ]
        $prev
    ]}
}

def "test enter event accepts only on a marked line" [] {
    let prev = {send: enter}
    assert equal (enter-event $prev) {until: [
        [
            {until: [(unmark-event) [{send: esc} $prev]]}
            {until: [{send: menuaccept} $prev]}
            {send: menu, name: nu_autocomplete_menu}
        ]
        $prev
    ]}
}

def "test mark accept event accepts only on a marked line" [] {
    let prev = {edit: pastecutbufferbefore}
    let unmark = unmark-event
    let steps = [
        {until: [$unmark (mark-event)]}
        {until: [$unmark [{send: menuaccept} {send: menu, name: nu_autocomplete_menu} (mark-event)]]}
        {until: [$unmark $prev]}
    ]
    assert equal (mark-accept-event $prev) {until: [($steps | append {edit: copyrightuntil, value: (char nul)}) $prev]}
    assert equal (mark-accept-event $prev --keep-selection) {until: [$steps $prev]}
}

def "test backspace event runs the previous backspace once" [] {
    let prev = {edit: backspace}
    let unmark = unmark-event
    assert equal (backspace-event $prev) {until: [
        [
            {until: [$unmark [$prev (mark-event)]]}
            {until: [$unmark [{send: esc} $prev {send: menu, name: nu_autocomplete_menu}]]}
            {edit: copyrightuntil, value: (char nul)}
        ]
        $prev
    ]}
}

def "test auto menu hides the selection" [] {
    let menu = $env.config.menus | where name == ide_completion_menu | first
    let auto = $menu | auto-menu
    assert equal $auto.name nu_autocomplete_menu
    assert equal $auto.style.selected_text $menu.style.text
    assert equal $auto.style.selected_match_text $menu.style.match_text
    assert equal ($auto | reject style name) ($menu | reject style name)
    let bare = {name: ide_completion_menu, style: {}} | auto-menu
    assert equal $bare.style {selected_text: default, selected_match_text: default}
}

def "test accept event reopens the menu only after an accept" [] {
    let prev = {send: right}
    let mark = {until: [{edit: moveright, select: true} {edit: moveleft, select: true}]}
    assert equal (accept-event $prev) {until: [
        [
            {until: [{send: menuaccept} [$prev $mark]]}
            {until: [{edit: swapcursorandanchor} {send: menu, name: ide_completion_menu}]}
            {edit: copyrightuntil, value: (char nul)}
        ]
        $prev
    ]}
}

def "test generated bindings are named, scoped to emacs and vi insert" [] {
    let gen = generate all []
    let b = $gen.bindings
    assert ($b | all {|kb| $kb | is-ours })
    assert equal ($b | get mode | uniq | sort) [emacs vi_insert]
    assert equal ($b | get name | uniq | length) ($b | length) "names are unique"
    # 128 trigger keys + enter/right/tab/left/ctrl_y per mode,
    # + backtab/esc/backspace/ctrl_n/ctrl_p in emacs
    assert equal ($b | length) (2 * (128 + 5) + 5)
    assert equal $gen.skipped []
}

def "test generated uppercase binding inserts the uppercase char" [] {
    let b = generate all [] | get bindings | kb-for emacs shift char_a
    assert equal ($b | length) 1
    assert equal $b.0.event (mark-trigger-event "A")
    let vi = generate all [] | get bindings | kb-for vi_insert shift char_a
    assert equal $vi.0.event (trigger-event "A")
}

def "test trigger keys already bound by the user are skipped" [] {
    let user = [(user-binding my_bang none "char_!" emacs {edit: insertstring, value: "!!"})]
    let gen = generate all $user
    assert equal ($gen.bindings | kb-for emacs none "char_u21" | length) 0
    assert equal ($gen.bindings | kb-for vi_insert none "char_u21" | length) 1
    assert equal $gen.skipped [{mode: emacs, modifier: none, keycode: "char_u21"}]
}

def "test control keys chain to the existing binding" [] {
    let my_enter = {send: submitornewline}
    let user = [(user-binding my_enter none enter [emacs vi_insert] $my_enter)]
    let gen = generate all $user
    assert equal ($gen.bindings | kb-for emacs none enter | get 0.event) (enter-event $my_enter)
    assert equal ($gen.bindings | kb-for vi_insert none enter | get 0.event) {until: [[{send: esc} $my_enter] $my_enter]}
    # Tab falls back to Nushell's default Tab binding when the menu is closed,
    # then reopens the IDE menu (after a lone candidate was accepted).
    let default_tab = $env.config.keybindings | where name == completion_menu | get 0.event
    let b = generate all $env.config.keybindings | get bindings
    let reopen = {send: menu, name: ide_completion_menu}
    assert equal ($b | kb-for emacs none tab | get 0.event) (nav-event {send: menunext} $default_tab)
    assert equal ($b | kb-for vi_insert none tab | get 0.event) {until: [[{until: [{send: menunext} $default_tab]} $reopen] $default_tab]}
    let default_backtab = $env.config.keybindings | where name == completion_previous | get 0.event
    assert equal ($b | kb-for emacs shift backtab | get 0.event) (nav-event {send: menuprevious} $default_backtab)
    assert equal ($b | kb-for vi_insert shift backtab | length) 0
}

def "test control keys fall back to reedline defaults" [] {
    let b = generate space [] | get bindings
    let unmark = unmark-event
    assert equal ($b | kb-for emacs none enter | get 0.event) (enter-event {send: enter})
    assert equal ($b | kb-for vi_insert none enter | get 0.event) {until: [[{send: esc} {send: enter}] {send: enter}]}
    assert equal ($b | kb-for emacs none tab | get 0.event) (nav-event {send: menunext} {send: none})
    assert equal ($b | kb-for vi_insert none tab | get 0.event) {until: [[{until: [{send: menunext} {send: none}]} {send: menu, name: ide_completion_menu}] {send: none}]}
    assert equal ($b | kb-for emacs shift backtab | get 0.event) (nav-event {send: menuprevious} {send: none})
    assert equal ($b | kb-for emacs none esc | get 0.event) {until: [[{send: esc} $unmark] {send: esc}]}
    let right = {until: [{send: historyhintcomplete} {send: right}]}
    assert equal ($b | kb-for emacs none right | get 0.event) {until: [[{send: esc} $unmark $right] $right]}
    assert equal ($b | kb-for vi_insert none right | get 0.event) {until: [[{send: esc} $right] $right]}
    assert equal ($b | kb-for emacs none left | get 0.event) {until: [[{send: esc} $unmark {send: left}] {send: left}]}
    assert equal ($b | kb-for vi_insert none left | get 0.event) {until: [[{send: esc} {send: left}] {send: left}]}
    let down = {until: [{send: menudown} {send: down}]}
    assert equal ($b | kb-for emacs control char_n | get 0.event) (nav-event {send: menunext} $down)
    let up = {until: [{send: menuup} {send: up}]}
    assert equal ($b | kb-for emacs control char_p | get 0.event) (nav-event {send: menuprevious} $up)
    assert equal ($b | kb-for vi_insert control char_n | length) 0
    assert equal ($b | kb-for emacs none backspace | get 0.event) (backspace-event {edit: backspace})
    assert equal ($b | kb-for vi_insert none backspace | length) 0
    # Up and Down keep their previous bindings (history walking with no menu).
    assert equal ($b | where keycode in [up down] | length) 0
    assert equal ($b | kb-for emacs control char_y | get 0.event) (mark-accept-event {edit: pastecutbufferbefore})
    assert equal ($b | kb-for vi_insert control char_y | get 0.event) (accept-event {send: none})
}

def "test trigger key lookup keys are normalized" [] {
    for k in (trigger-keys all) {
        assert equal $k.key $"(normalize-modifier $k.modifier) (normalize-keycode $k.keycode)" $k.id
    }
}

def "test the last matching existing binding wins" [] {
    let user = [
        (user-binding first Control char_A emacs {send: up})
        (user-binding last control_none char_u61 [emacs vi_insert] {send: down})
        (user-binding normal control char_a vi_normal {send: left})
        (user-binding nu_autocomplete_emacs_control_a control char_a emacs {send: right})
    ]
    assert equal ($user | find-existing emacs control char_a | get name) last
    assert equal ($user | find-existing vi_insert Control char_A | get name) last
    assert equal ($user | first 1 | find-existing vi_insert control char_a) null
    assert equal ($user | find-existing emacs none char_a) null
}

def "test ctrl y chains to the existing binding" [] {
    let my_y = {edit: insertstring, value: "yy"}
    let user = [(user-binding my_y Control char_Y vi_insert $my_y)]
    let b = generate space $user | get bindings
    assert equal ($b | kb-for vi_insert control char_y | get 0.event) (accept-event $my_y)
    assert equal ($b | kb-for emacs control char_y | get 0.event) (mark-accept-event {edit: pastecutbufferbefore})
}

def "test accept key specs parse to modifier and keycode" [] {
    assert equal (parse-key-spec right) {modifier: none, keycode: right}
    assert equal (parse-key-spec ctrl+y) {modifier: control, keycode: char_y}
    assert equal (parse-key-spec CONTROL+Y) {modifier: control, keycode: char_y}
    assert equal (parse-key-spec alt+l) {modifier: alt, keycode: char_l}
    assert equal (parse-key-spec shift+ctrl+right) {modifier: control_shift, keycode: right}
    assert equal (parse-key-spec "ctrl+,") {modifier: control, keycode: char_u2c}
    assert equal (parse-key-spec ctrl++) {modifier: control, keycode: char_u2b}
    assert equal (parse-key-spec enter) {modifier: none, keycode: enter}
    assert equal (parse-key-spec F5) {modifier: none, keycode: f5}
    assert equal (parse-key-spec ctrl+tab) {modifier: control, keycode: tab}
}

def "test invalid accept key specs are rejected" [] {
    for spec in [tab backtab esc backspace left up down ctrl+n ctrl+p a A shift+a "1" "/" space shift+space ctrl+alt+x hyper+x ctrl+foo f36 ""] {
        let msg = try { parse-key-spec $spec; null } catch {|e| $e.msg }
        assert ($msg != null) $"accepted invalid spec '($spec)'"
        assert ($msg | str starts-with "invalid accept key") $msg
    }
}

def "test duplicate accept keys are dropped" [] {
    assert equal (parse-accept-keys [ctrl+y control+Y right]) [{modifier: control, keycode: char_y} {modifier: none, keycode: right}]
}

def "test default accept key is ctrl y" [] {
    assert equal $DEFAULT_ACCEPT_KEYS [ctrl+y]
    let b = generate space [] | get bindings
    assert equal ($b | kb-for emacs control char_y | get 0.event) (mark-accept-event {edit: pastecutbufferbefore})
    assert equal ($b | kb-for vi_insert control char_y | get 0.event) (accept-event {send: none})
    assert equal ($b | kb-for emacs none right | length) 1
}

def "test right as accept key accepts" [] {
    let b = generate space [] [right ctrl+y] | get bindings
    let right = {until: [{send: historyhintcomplete} {send: right}]}
    assert equal ($b | kb-for emacs none right | get 0.event) (mark-accept-event $right)
    assert equal ($b | kb-for vi_insert none right | get 0.event) (accept-event $right)
    assert equal ($b | kb-for emacs none right | length) 1
    assert equal ($b | kb-for emacs control char_y | get 0.event) (mark-accept-event {edit: pastecutbufferbefore})
}

def "test enter as accept key accepts instead of closing in vi insert" [] {
    let b = generate space [] [enter] | get bindings
    # Emacs Enter already accepts a selected candidate.
    assert equal ($b | kb-for emacs none enter | get 0.event) (enter-event {send: enter})
    assert equal ($b | kb-for emacs none enter | length) 1
    # Vi insert has no Enter entry in Reedline's table but submits on Enter.
    assert equal ($b | kb-for vi_insert none enter | get 0.event) {until: [{send: menuaccept} {send: enter}]}
    assert equal ($b | kb-for emacs control char_y | length) 0
    # space trigger (2) + tab, left, right, enter,
    # + backtab, esc, backspace, ctrl_n, ctrl_p in emacs
    assert equal ($b | where mode == emacs | length) 11
    assert equal ($b | where mode == vi_insert | length) 6
}

def "test right that is not an accept key closes the menu and moves" [] {
    let b = generate space [] [ctrl+y] | get bindings
    let right = {until: [{send: historyhintcomplete} {send: right}]}
    assert equal ($b | kb-for emacs none right | get 0.event) {until: [[{send: esc} (unmark-event) $right] $right]}
    assert equal ($b | kb-for emacs none enter | get 0.event) (enter-event {send: enter})
    let my_right = {send: right}
    let user = [(user-binding my_right none right emacs $my_right)]
    let b = generate space $user [ctrl+y] | get bindings
    assert equal ($b | kb-for emacs none right | get 0.event) {until: [[{send: esc} (unmark-event) $my_right] $my_right]}
}

def "test accept keys chain to reedline defaults of any key" [] {
    let b = generate space [] [alt+enter ctrl+right f5] | get bindings
    assert equal ($b | kb-for emacs alt enter | get 0.event) (mark-accept-event {edit: insertnewline})
    assert equal ($b | kb-for vi_insert alt enter | get 0.event) (accept-event {edit: insertnewline})
    let word = {until: [{send: historyhintwordcomplete} {edit: movewordright, select: false}]}
    assert equal ($b | kb-for emacs control right | get 0.event) (mark-accept-event $word)
    assert equal ($b | kb-for vi_insert none f5 | get 0.event) (accept-event {send: none})
}

def "test accept keys that select do not reopen the menu" [] {
    let b = generate space [] [shift+right] | get bindings
    let select = {edit: moveright, select: true}
    assert equal ($b | kb-for emacs control_shift right | length) 0
    assert equal ($b | kb-for emacs shift right | get 0.event) (mark-accept-event $select --keep-selection)
    assert equal ($b | kb-for vi_insert shift right | get 0.event) {until: [{send: menuaccept} $select]}
    let my_y = [{edit: movewordleft, select: true} {send: repaint}]
    let user = [(user-binding my_y control char_y vi_insert {until: $my_y})]
    let b = generate space $user | get bindings
    assert equal ($b | kb-for vi_insert control char_y | get 0.event) {until: [{send: menuaccept} {until: $my_y}]}
}

def "test vi normal mode is never bound" [] {
    let b = generate all $env.config.keybindings | get bindings
    assert equal ($b | where mode != emacs and mode != vi_insert | length) 0
}

# --- cache ------------------------------------------------------------------

# Run `body` with a new temporary directory, removed afterwards.
def with-temp-dir [body: closure]: nothing -> nothing {
    let dir = mktemp --directory
    let err = try { do $body $dir; null } catch {|e| $e.msg }
    rm --recursive --force $dir
    if $err != null { error make {msg: $err} }
}

def read-cache [dir: string]: nothing -> any {
    open --raw ($dir | path join $CACHE_FILE) | from msgpack
}

def write-cache [dir: string]: any -> nothing {
    to msgpack | save --raw --force ($dir | path join $CACHE_FILE)
}

def history-hints []: list -> list {
    where {|c| ($c.description? | default "") == history }
}

def "test history source lists the newest extending entry first" [] {
    with-temp-dir {|dir|
        let db = $dir | path join history.sqlite3
        [[id command_line]; [1 "git commit -m old"] [2 "git checkout main"] [3 "git commit -m new"] [4 "git c"]]
        | into sqlite $db --table-name history
        let source = completion-source alphabetical $db --history-hint
        let candidates = do $source "git c" {cursor: 5}
        assert equal ($candidates | first) {value: "git commit -m new", description: history, span: {start: 0, end: 5}}
        assert equal ($candidates | history-hints | length) 1
        assert equal (do $source "git commit -m new" {cursor: 17} | history-hints) [] "an equal entry is no hint"
        assert equal (do $source "  " {cursor: 2} | history-hints) [] "no hint on a blank line"
        assert equal (do (completion-source alphabetical ($dir | path join missing.sqlite3) --history-hint) "git c" {cursor: 5} | history-hints) []
    }
}

# Files and a directory in `dir` with known modification times (newest:
# `old dir/`, `b`, then `a` and `c` with the same time).
def make-dated-tree [dir: string]: nothing -> nothing {
    mkdir ($dir | path join "old dir")
    for f in [[path date]; ["old dir/x" "2024-01-01"] ["old dir/y" "2025-01-01"] [a "2021-01-01"] [b "2023-01-01"] [c "2021-01-01"] ["old dir" "2026-01-01"]] {
        ^touch -d $f.date ($dir | path join $f.path)
    }
}

# Run a source made by `completion-source` on `line`, with the cursor at its end.
def complete-with [source: closure, line: string]: nothing -> list {
    do $source $line {cursor: ($line | str length)}
}

# The file names of path candidates, without quotes or a trailing slash.
def path-names []: list -> list {
    each {|c| $c.display_override? | default $c.value | path basename }
}

# `commandline complete` resolves relative paths against the directory nu
# started in, not `$env.PWD`, so the checks below use absolute paths.
def "test path source lists path candidates newest first" [] {
    with-temp-dir {|dir|
        let tree = $dir | path join tree
        make-dated-tree $tree
        let source = completion-source modified
        assert equal (complete-with $source $"ls ($tree)/" | path-names) ["old dir" b a c]
        assert equal (complete-with $source $"ls `($tree)/old dir/" | path-names) [y x]
        # The history hint stays first.
        let db = $dir | path join history.sqlite3
        [[id command_line]; [1 $"ls ($tree)/a"]] | into sqlite $db --table-name history
        let hinted = complete-with (completion-source modified $db --history-hint) $"ls ($tree)/"
        assert equal ($hinted | first | get value) $"ls ($tree)/a"
        assert equal ($hinted | skip 1 | path-names) ["old dir" b a c]
        # A bare `ls ` lists the current directory.
        cd $tree
        let script = $"use ($ROOT | path join nu-autocomplete keybindings.nu | to nuon) completion-source
            do \(completion-source modified\) 'ls ' {cursor: 3} | get value | to nuon"
        assert equal (^$nu.current-exe -n -c $script | from nuon) ["`old dir/`" b a c]
    }
}

def "test path source keeps the order after a name prefix" [] {
    with-temp-dir {|dir|
        make-dated-tree $dir
        touch ($dir | path join "old file")
        for line in [$"ls ($dir)/ol" $"ls `($dir)/old dir/y"] {
            assert equal (complete-with (completion-source modified) $line) ($line | commandline complete --detailed) $line
        }
    }
}

def "test alphabetical path sort keeps the order" [] {
    with-temp-dir {|dir|
        make-dated-tree $dir
        let line = $"ls ($dir)/"
        let candidates = complete-with (completion-source alphabetical) $line
        assert equal $candidates ($line | commandline complete --detailed)
        assert equal ($candidates | path-names) [a b c "old dir"]
    }
}

def "test cached generate stores and reuses the generate result" [] {
    with-temp-dir {|dir|
        let user = [(user-binding my_bang none "char_!" emacs {edit: insertstring, value: "!!"})]
        let fresh = generate all $user
        assert equal (cached-generate $dir all $user) $fresh "miss"
        assert equal (read-cache $dir | get generated) $fresh
        assert equal (cached-generate $dir all $user) $fresh "hit"
        # A hit comes from the file: an entry edited under the same key is returned.
        let c = read-cache $dir
        {key: $c.key, generated: ($c.generated | update skipped [marker])} | write-cache $dir
        assert equal (cached-generate $dir all $user | get skipped) [marker]
    }
}

def "test cached generate misses and rewrites on changed input" [] {
    with-temp-dir {|dir|
        let user = [(user-binding my_right none right emacs {send: right})]
        let calls = [
            [space [] [ctrl+y]]
            [space [] [right]]
            [space $user [right]]
            [all $user [right]]
        ]
        let keys = $calls | each {|c|
            assert equal (cached-generate $dir $c.0 $c.1 $c.2) (generate $c.0 $c.1 $c.2)
            assert equal (read-cache $dir | get generated) (generate $c.0 $c.1 $c.2)
            read-cache $dir | get key
        }
        assert equal ($keys | uniq | length) ($calls | length)
        assert equal (ls $dir | get name | path basename) [$CACHE_FILE] "one file"
    }
}

def "test cached generate falls back on a corrupt cache file" [] {
    with-temp-dir {|dir|
        let fresh = generate space []
        "not msgpack" | save --raw ($dir | path join $CACHE_FILE)
        assert equal (cached-generate $dir space []) $fresh
        assert equal (read-cache $dir | get generated) $fresh "rewritten"
        let key = read-cache $dir | get key
        for bad in [{key: $key} {key: $key, generated: {bindings: "x", skipped: []}} {key: $key, generated: {bindings: []}} [$key]] {
            $bad | write-cache $dir
            assert equal (cached-generate $dir space []) $fresh ($bad | to nuon)
        }
    }
}

def "test cached generate works without a writable cache dir" [] {
    with-temp-dir {|dir|
        # A dir below a regular file can be neither created nor written.
        let blocker = $dir | path join file
        "" | save $blocker
        let bad = $blocker | path join sub
        assert equal (cached-generate $bad space []) (generate space [])
        assert equal (cached-generate $bad space []) (generate space [])
        assert equal (ls $dir | get name | path basename) [file]
    }
    assert equal (cached-generate null space []) (generate space [])
}

def "test cached generate ignores mv and rm aliases" [] {
    with-temp-dir {|dir|
        # Aliases defined before `use` apply inside the module, as in a config.
        let script = $"
            alias mv = mv -i
            alias rm = rm -i
            use ($ROOT | path join nu-autocomplete keybindings.nu) cached-generate
            cached-generate ($dir | to nuon) space [] | ignore
            cached-generate ($dir | to nuon) all [] | ignore
        "
        ^$nu.current-exe -n -c $script o+e>| ignore
        assert equal (read-cache $dir | get generated) (generate all []) "the second write replaced the first"
        assert equal (ls $dir | get name | path basename) [$CACHE_FILE]
    }
}

def "test cached generate skips values the cache cannot keep" [] {
    with-temp-dir {|dir|
        # A closure cannot be serialized, and msgpack turns a filesize into an int.
        for event in [{send: enter, cl: {|| 1 }} {send: enter, size: 1kb}] {
            let user = [(user-binding my_enter none enter emacs $event)]
            assert equal (cached-generate $dir space $user) (generate space $user)
            assert equal (ls $dir | length) 0
        }
    }
}

# --- enable / disable -------------------------------------------------------

def --env "test use alone does not change config" [] {
    # The module is already imported at the top of this file.
    assert equal ($env.config.keybindings | ours | length) 0
    assert equal (nu-autocomplete status | get enabled) false
}

def --env "test enable installs bindings and completion settings" [] {
    $env.config.completions.quick = true
    $env.config.completions.partial = true
    nu-autocomplete enable
    assert equal ($env.config.keybindings | ours | length) 271
    assert equal ($env.config.completions | select quick partial persistent_menus) {quick: false, partial: false, persistent_menus: false}
    let st = nu-autocomplete status
    assert equal $st.enabled true
    assert equal $st.trigger all
    assert equal $st.keybindings_by_mode {emacs: 138, vi_insert: 133}
    let menu = $env.config.menus | where name == ide_completion_menu | first
    assert equal ($env.config.menus | where name == nu_autocomplete_menu) [($menu | auto-menu)]
}

def --env "test enable is idempotent" [] {
    nu-autocomplete enable
    let first = $env.config.keybindings
    nu-autocomplete enable
    assert equal $env.config.keybindings $first
    assert equal ($env.config.keybindings | ours | get name | uniq | length) ($env.config.keybindings | ours | length)
}

def --env "test enable with another trigger set replaces bindings" [] {
    nu-autocomplete enable
    nu-autocomplete enable --trigger space
    assert equal ($env.config.keybindings | ours | length) 19
    assert equal (nu-autocomplete status | get trigger) space
}

def --env "test enable with other accept keys replaces bindings" [] {
    nu-autocomplete enable --accept-keys [enter]
    assert equal (nu-autocomplete status | get accept_keys) [enter]
    assert equal (nu-autocomplete status | get keybindings_by_mode) {emacs: 137, vi_insert: 132}
    assert equal ($env.config.keybindings | ours | kb-for vi_insert none enter | get 0.event) {until: [{send: menuaccept} {send: enter}]}
    nu-autocomplete enable
    assert equal (nu-autocomplete status | get accept_keys) [ctrl+y]
    assert equal ($env.config.keybindings | ours | length) 271
    assert equal ($env.config.keybindings | ours | get name | uniq | length) 271
    assert equal ($env.config.keybindings | ours | kb-for emacs none enter | get 0.event) (enter-event {send: enter})
}

def --env "test enable rejects an invalid accept key without changes" [] {
    nu-autocomplete enable --accept-keys [enter]
    let before = $env.config
    let before_state = $env.__NU_AUTOCOMPLETE
    assert error { nu-autocomplete enable --accept-keys [right tab] }
    assert equal $env.config $before
    assert equal $env.__NU_AUTOCOMPLETE $before_state
}

def --env "test disable after custom accept keys restores keybindings" [] {
    $env.config.keybindings ++= [(user-binding my_y control char_y emacs {edit: insertstring, value: "y"})]
    let before = $env.config.keybindings
    nu-autocomplete enable --accept-keys [ctrl+y enter]
    nu-autocomplete enable --accept-keys [alt+l]
    nu-autocomplete disable
    assert equal $env.config.keybindings $before
}

def --env "test enable rejects an unknown trigger set" [] {
    let before = $env.config.keybindings
    assert error { nu-autocomplete enable --trigger letters }
    assert equal $env.config.keybindings $before
}

def --env "test disable restores keybindings and settings" [] {
    $env.config.keybindings ++= [(user-binding my_bang none "char_!" emacs {edit: insertstring, value: "!!"})]
    $env.config.completions.quick = true
    $env.config.completions.partial = false
    $env.config.completions.persistent_menus = true
    let before_kb = $env.config.keybindings
    let before_comp = $env.config.completions
    let before_color = $env.config.color_config
    nu-autocomplete enable
    nu-autocomplete enable
    nu-autocomplete disable
    assert equal $env.config.keybindings $before_kb
    assert equal $env.config.completions $before_comp
    assert equal $env.config.color_config $before_color
    assert equal (nu-autocomplete status | get enabled) false
    # Menus cannot be removed; the unused auto menu stays defined.
    assert equal ($env.config.menus | where name == nu_autocomplete_menu | length) 1
}

def --env "test disable keeps settings the user changed after enable" [] {
    $env.config.completions.quick = true
    $env.config.completions.partial = true
    nu-autocomplete enable
    # The user changes one setting we manage, and an unrelated one.
    $env.config.completions.partial = true
    $env.config.completions.case_sensitive = true
    nu-autocomplete disable
    assert equal $env.config.completions.quick true "restored: still had our value"
    assert equal $env.config.completions.partial true "kept: user changed it"
    assert equal $env.config.completions.case_sensitive true "unrelated setting untouched"
}

def --env "test enable hides the selection and disable restores it" [] {
    $env.config.color_config.selection = "reverse"
    nu-autocomplete enable
    assert equal $env.config.color_config.selection {attr: n}
    assert equal (nu-autocomplete status | get selection_style) {attr: n}
    nu-autocomplete enable
    nu-autocomplete disable
    assert equal $env.config.color_config.selection "reverse"
}

def --env "test disable unsets a selection style that was unset" [] {
    $env.config.color_config = ($env.config.color_config | reject --optional selection)
    let before = $env.config.color_config
    nu-autocomplete enable
    nu-autocomplete disable
    assert equal $env.config.color_config $before
}

def --env "test disable keeps a selection style the user set after enable" [] {
    nu-autocomplete enable
    $env.config.color_config.selection = {attr: u}
    nu-autocomplete disable
    assert equal $env.config.color_config.selection {attr: u}
}

def --env "test disable keeps keybindings the user added after enable" [] {
    nu-autocomplete enable
    $env.config.keybindings ++= [(user-binding later none f5 emacs {send: clearscreen})]
    nu-autocomplete disable
    assert equal ($env.config.keybindings | ours | length) 0
    assert equal ($env.config.keybindings | where name == later | length) 1
}

def menu-source [name: string]: nothing -> any {
    $env.config.menus | where name == $name | get 0.source
}

def --env set-menu-source [source: any]: nothing -> nothing {
    $env.config.menus = ($env.config.menus | each {|m| if $m.name == ide_completion_menu { $m | merge {source: $source} } else { $m } })
}

def --env "test enable keeps the other menus" [] {
    $env.config.history.file_format = "plaintext"
    let before = $env.config.menus
    nu-autocomplete enable --path-sort alphabetical
    assert equal ($env.config.menus | where name != nu_autocomplete_menu) $before
    assert equal (menu-source ide_completion_menu) null
    assert equal (nu-autocomplete status | get history_hint) false
    assert equal (nu-autocomplete status | get path_sort) alphabetical
}

def --env "test plaintext history adds the path source and disable removes it" [] {
    $env.config.history.file_format = "plaintext"
    let before = $env.config.menus
    nu-autocomplete enable
    assert equal (menu-source ide_completion_menu) (completion-source modified)
    assert equal (menu-source nu_autocomplete_menu) (completion-source modified)
    assert equal (nu-autocomplete status | select history_hint path_sort) {history_hint: false, path_sort: modified}
    nu-autocomplete disable
    assert equal ($env.config.menus | where name != nu_autocomplete_menu) $before
}

def --env "test enable rejects an unknown path sort without changes" [] {
    nu-autocomplete enable
    let before = $env.config
    let before_state = $env.__NU_AUTOCOMPLETE
    let msg = try { nu-autocomplete enable --path-sort newest; null } catch {|e| $e.msg }
    assert equal $msg "unknown path sort 'newest'; expected 'modified' or 'alphabetical'"
    assert equal $env.config $before
    assert equal $env.__NU_AUTOCOMPLETE $before_state
}

def --env "test sqlite history adds the history source and disable removes it" [] {
    $env.config.history.file_format = "sqlite"
    let before = $env.config.menus
    nu-autocomplete enable
    nu-autocomplete enable
    let ours = completion-source modified
    assert equal (menu-source ide_completion_menu) $ours
    assert equal (menu-source nu_autocomplete_menu) $ours
    assert equal (nu-autocomplete status | get history_hint) true
    nu-autocomplete disable
    assert equal ($env.config.menus | where name != nu_autocomplete_menu) $before
}

def --env "test enable without the history hint leaves the menu source unset" [] {
    $env.config.history.file_format = "sqlite"
    let before = $env.config.menus
    nu-autocomplete enable --no-history-hint --path-sort alphabetical
    assert equal ($env.config.menus | where name != nu_autocomplete_menu) $before
    assert equal (menu-source nu_autocomplete_menu) null
    assert equal (nu-autocomplete status | get history_hint) false
    nu-autocomplete enable
    assert equal (menu-source ide_completion_menu) (completion-source modified)
    nu-autocomplete enable --no-history-hint --path-sort alphabetical
    assert equal ($env.config.menus | where name != nu_autocomplete_menu) $before
}

def --env "test enable keeps a menu source the user set before" [] {
    $env.config.history.file_format = "sqlite"
    let mine = {|buffer| [] }
    set-menu-source $mine
    let before = $env.config.menus
    nu-autocomplete enable
    assert equal (menu-source ide_completion_menu) $mine
    assert equal (menu-source nu_autocomplete_menu) $mine
    assert equal (nu-autocomplete status | get history_hint) false
    nu-autocomplete disable
    assert equal ($env.config.menus | where name != nu_autocomplete_menu) $before
}

def --env "test disable keeps a menu source the user set after enable" [] {
    $env.config.history.file_format = "sqlite"
    nu-autocomplete enable
    let mine = {|buffer| [] }
    set-menu-source $mine
    nu-autocomplete disable
    assert equal (menu-source ide_completion_menu) $mine
}

def --env "test disable without enable is a no-op" [] {
    let before = $env.config
    nu-autocomplete disable
    assert equal $env.config $before
}

# --- runner -----------------------------------------------------------------

# Each test runs in its own closure, so `$env.config` changes do not leak
# between tests.
const TESTS = [
    "test trigger keys cover printable ASCII"
    "test uppercase letters are bound as shift plus lowercase keycode"
    "test symbols are bound with and without shift"
    "test space trigger set only binds space"
    "test unknown trigger set is rejected"
    "test keycode normalization"
    "test trigger event inserts once then opens the menu"
    "test mark trigger event accepts the selection then inserts once"
    "test mark selects a grapheme next to the cursor in place"
    "test nav event switches to the selecting menu before moving"
    "test enter event accepts only on a marked line"
    "test mark accept event accepts only on a marked line"
    "test backspace event runs the previous backspace once"
    "test auto menu hides the selection"
    "test history source lists the newest extending entry first"
    "test path source lists path candidates newest first"
    "test path source keeps the order after a name prefix"
    "test alphabetical path sort keeps the order"
    "test accept event reopens the menu only after an accept"
    "test generated bindings are named, scoped to emacs and vi insert"
    "test generated uppercase binding inserts the uppercase char"
    "test trigger keys already bound by the user are skipped"
    "test control keys chain to the existing binding"
    "test control keys fall back to reedline defaults"
    "test trigger key lookup keys are normalized"
    "test the last matching existing binding wins"
    "test ctrl y chains to the existing binding"
    "test accept key specs parse to modifier and keycode"
    "test invalid accept key specs are rejected"
    "test duplicate accept keys are dropped"
    "test default accept key is ctrl y"
    "test right as accept key accepts"
    "test enter as accept key accepts instead of closing in vi insert"
    "test right that is not an accept key closes the menu and moves"
    "test accept keys chain to reedline defaults of any key"
    "test accept keys that select do not reopen the menu"
    "test vi normal mode is never bound"
    "test cached generate stores and reuses the generate result"
    "test cached generate misses and rewrites on changed input"
    "test cached generate falls back on a corrupt cache file"
    "test cached generate works without a writable cache dir"
    "test cached generate ignores mv and rm aliases"
    "test cached generate skips values the cache cannot keep"
    "test use alone does not change config"
    "test enable installs bindings and completion settings"
    "test enable is idempotent"
    "test enable with another trigger set replaces bindings"
    "test enable with other accept keys replaces bindings"
    "test enable rejects an invalid accept key without changes"
    "test disable after custom accept keys restores keybindings"
    "test enable rejects an unknown trigger set"
    "test disable restores keybindings and settings"
    "test disable keeps settings the user changed after enable"
    "test enable hides the selection and disable restores it"
    "test disable unsets a selection style that was unset"
    "test disable keeps a selection style the user set after enable"
    "test disable keeps keybindings the user added after enable"
    "test enable keeps the other menus"
    "test plaintext history adds the path source and disable removes it"
    "test enable rejects an unknown path sort without changes"
    "test sqlite history adds the history source and disable removes it"
    "test enable without the history hint leaves the menu source unset"
    "test enable keeps a menu source the user set before"
    "test disable keeps a menu source the user set after enable"
    "test disable without enable is a no-op"
]

def run-test [name: string]: nothing -> any {
    try {
        match $name {
            "test trigger keys cover printable ASCII" => { test trigger keys cover printable ASCII }
            "test uppercase letters are bound as shift plus lowercase keycode" => { test uppercase letters are bound as shift plus lowercase keycode }
            "test symbols are bound with and without shift" => { test symbols are bound with and without shift }
            "test space trigger set only binds space" => { test space trigger set only binds space }
            "test unknown trigger set is rejected" => { test unknown trigger set is rejected }
            "test keycode normalization" => { test keycode normalization }
            "test trigger event inserts once then opens the menu" => { test trigger event inserts once then opens the menu }
            "test mark trigger event accepts the selection then inserts once" => { test mark trigger event accepts the selection then inserts once }
            "test mark selects a grapheme next to the cursor in place" => { test mark selects a grapheme next to the cursor in place }
            "test nav event switches to the selecting menu before moving" => { test nav event switches to the selecting menu before moving }
            "test enter event accepts only on a marked line" => { test enter event accepts only on a marked line }
            "test mark accept event accepts only on a marked line" => { test mark accept event accepts only on a marked line }
            "test backspace event runs the previous backspace once" => { test backspace event runs the previous backspace once }
            "test auto menu hides the selection" => { test auto menu hides the selection }
            "test history source lists the newest extending entry first" => { test history source lists the newest extending entry first }
            "test path source lists path candidates newest first" => { test path source lists path candidates newest first }
            "test path source keeps the order after a name prefix" => { test path source keeps the order after a name prefix }
            "test alphabetical path sort keeps the order" => { test alphabetical path sort keeps the order }
            "test accept event reopens the menu only after an accept" => { test accept event reopens the menu only after an accept }
            "test generated bindings are named, scoped to emacs and vi insert" => { test generated bindings are named, scoped to emacs and vi insert }
            "test generated uppercase binding inserts the uppercase char" => { test generated uppercase binding inserts the uppercase char }
            "test trigger keys already bound by the user are skipped" => { test trigger keys already bound by the user are skipped }
            "test control keys chain to the existing binding" => { test control keys chain to the existing binding }
            "test control keys fall back to reedline defaults" => { test control keys fall back to reedline defaults }
            "test trigger key lookup keys are normalized" => { test trigger key lookup keys are normalized }
            "test the last matching existing binding wins" => { test the last matching existing binding wins }
            "test ctrl y chains to the existing binding" => { test ctrl y chains to the existing binding }
            "test accept key specs parse to modifier and keycode" => { test accept key specs parse to modifier and keycode }
            "test invalid accept key specs are rejected" => { test invalid accept key specs are rejected }
            "test duplicate accept keys are dropped" => { test duplicate accept keys are dropped }
            "test default accept key is ctrl y" => { test default accept key is ctrl y }
            "test right as accept key accepts" => { test right as accept key accepts }
            "test enter as accept key accepts instead of closing in vi insert" => { test enter as accept key accepts instead of closing in vi insert }
            "test right that is not an accept key closes the menu and moves" => { test right that is not an accept key closes the menu and moves }
            "test accept keys chain to reedline defaults of any key" => { test accept keys chain to reedline defaults of any key }
            "test accept keys that select do not reopen the menu" => { test accept keys that select do not reopen the menu }
            "test vi normal mode is never bound" => { test vi normal mode is never bound }
            "test cached generate stores and reuses the generate result" => { test cached generate stores and reuses the generate result }
            "test cached generate misses and rewrites on changed input" => { test cached generate misses and rewrites on changed input }
            "test cached generate falls back on a corrupt cache file" => { test cached generate falls back on a corrupt cache file }
            "test cached generate works without a writable cache dir" => { test cached generate works without a writable cache dir }
            "test cached generate ignores mv and rm aliases" => { test cached generate ignores mv and rm aliases }
            "test cached generate skips values the cache cannot keep" => { test cached generate skips values the cache cannot keep }
            "test use alone does not change config" => { test use alone does not change config }
            "test enable installs bindings and completion settings" => { test enable installs bindings and completion settings }
            "test enable is idempotent" => { test enable is idempotent }
            "test enable with another trigger set replaces bindings" => { test enable with another trigger set replaces bindings }
            "test enable with other accept keys replaces bindings" => { test enable with other accept keys replaces bindings }
            "test enable rejects an invalid accept key without changes" => { test enable rejects an invalid accept key without changes }
            "test disable after custom accept keys restores keybindings" => { test disable after custom accept keys restores keybindings }
            "test enable rejects an unknown trigger set" => { test enable rejects an unknown trigger set }
            "test disable restores keybindings and settings" => { test disable restores keybindings and settings }
            "test disable keeps settings the user changed after enable" => { test disable keeps settings the user changed after enable }
            "test enable hides the selection and disable restores it" => { test enable hides the selection and disable restores it }
            "test disable unsets a selection style that was unset" => { test disable unsets a selection style that was unset }
            "test disable keeps a selection style the user set after enable" => { test disable keeps a selection style the user set after enable }
            "test disable keeps keybindings the user added after enable" => { test disable keeps keybindings the user added after enable }
            "test enable keeps the other menus" => { test enable keeps the other menus }
            "test plaintext history adds the path source and disable removes it" => { test plaintext history adds the path source and disable removes it }
            "test enable rejects an unknown path sort without changes" => { test enable rejects an unknown path sort without changes }
            "test sqlite history adds the history source and disable removes it" => { test sqlite history adds the history source and disable removes it }
            "test enable without the history hint leaves the menu source unset" => { test enable without the history hint leaves the menu source unset }
            "test enable keeps a menu source the user set before" => { test enable keeps a menu source the user set before }
            "test disable keeps a menu source the user set after enable" => { test disable keeps a menu source the user set after enable }
            "test disable without enable is a no-op" => { test disable without enable is a no-op }
            _ => (error make {msg: $"no such test: ($name)"})
        }
        null
    } catch {|err| $err.msg }
}

def main [] {
    let results = $TESTS | each {|name| {name: $name, error: (do { run-test $name })} }
    for r in $results {
        if $r.error == null {
            print $"ok    ($r.name)"
        } else {
            print $"FAIL  ($r.name): ($r.error)"
        }
    }
    let failed = $results | where error != null | length
    print $"\n($results | length) tests, ($failed) failed"
    if $failed > 0 { exit 1 }
}
