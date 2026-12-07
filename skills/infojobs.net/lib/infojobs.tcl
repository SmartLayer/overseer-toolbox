# infojobs.tcl - what the two job actions share: opening an InfoJobs page and
# waiting out the site's browser check, reading the data the page carries,
# and the JSON and text helpers both records are built with.
#
# A search page and a posting page each carry their data inline, as
# `window.__INITIAL_PROPS__ = JSON.parse("...")`: a JSON string inside a JSON
# string. The page's own script empties the global once it has read it, so the
# data is read from the script text in the DOM, not from the global.

package require json
package require json::write
::json::write indented 0
::json::write aligned 0

# The harness defines the envelope procs and `log` in every skill's sandbox.
# A direct-tclsh run has neither.
if {![llength [info commands envelope_ok]]} {
    source [file join [file dirname [info script]] .. .. .. lib envelope.tcl]
}
if {![llength [info commands log]]} {
    proc log {msg} { catch {puts stderr "  \[skill\] $msg"} }
}

set ::IJ_BASE "https://www.infojobs.net"

# ---- opening a page ---------------------------------------------------------

# What the page in front of us is, as one JSON line: where it landed, its
# title, whether the data script is present, whether it is the browser check
# ("No podemos identificar tu navegador") or the robot question ("¿Eres humano o
# un robot?"), and the notice a posting that no longer takes applications shows.
set ::IJ_LOOK {(function(){
  var ss = document.scripts, props = false;
  for (var i = 0; i < ss.length; i++) {
    if (ss[i].text.indexOf('window.__INITIAL_PROPS__') >= 0) { props = true; break; }
  }
  var b = (document.body && document.body.innerText) || '';
  var gone = b.match(/Ya no se aceptan m[^\n.]*/);
  return JSON.stringify({u: location.href, t: document.title, props: props,
    ready: document.readyState,
    check: b.indexOf('No podemos identificar tu navegador') >= 0
        || b.indexOf('To regain access, please make sure that cookies and JavaScript') >= 0,
    captcha: !!document.querySelector('#captcha-box, .captcha-box')
        || b.indexOf('Eres humano o un robot') >= 0,
    notice: gone ? gone[0] : ''});
})()}

# How long a browser check page, or a page still loading, is waited for
# before the run gives up on it.
set ::IJ_CHECK_SECS 30

# Navigate and wait until the page is one we can read. Returns a dict:
#   kind   props | gone | check | captcha | other
#   url, title, notice
#   html   the rendered DOM (kind props only)
# `check` means the browser check page was still up after IJ_CHECK_SECS.
# `captcha` is the robot question, which waits for a person's click, so it is
# returned at once rather than waited on.
proc ij_open {url} {
    nav $url --wait 2
    set term [dict get [state] terminal]
    if {$term ne ""} { error "the site stopped the run ($term) at $url" }
    set waited 0
    while {1} {
        # An empty answer is a page between documents: the check page
        # reloading into the page it guarded.
        set raw [eval $::IJ_LOOK]
        if {$raw eq ""} {
            set look [dict create u "" t "" props false ready loading check false captcha false notice ""]
        } else {
            set look [::json::json2dict $raw]
        }
        set kind other
        if {[dict get $look props] eq "true"} {
            set kind props
        } elseif {[string first /offer-no-accesible/ [dict get $look u]] >= 0} {
            set kind gone
        } elseif {[dict get $look captcha] eq "true"} {
            set kind captcha
        } elseif {[dict get $look check] eq "true"} {
            set kind check
        }
        set pending [expr {$kind eq "check" || ($kind eq "other" && [dict get $look ready] ne "complete")}]
        if {$pending && $waited < $::IJ_CHECK_SECS} {
            log "$kind page ([dict get $look ready]) at +${waited}s: $url"
            dwell 3
            incr waited 3
            continue
        }
        set r [dict create kind $kind url [dict get $look u] title [dict get $look t] \
                   notice [dict get $look notice]]
        if {$kind eq "props"} { dict set r html [dump] }
        return $r
    }
}

# The fault line for a page that opened as neither data nor a gone posting.
proc ij_unread {page} {
    if {[dict get $page kind] eq "check"} {
        return "infojobs.net still showed its browser check page (\"No podemos identificar tu navegador\") after $::IJ_CHECK_SECS s at [dict get $page url]"
    }
    if {[dict get $page kind] eq "captcha"} {
        return "infojobs.net is blocking this address: it asks \"¿Eres humano o un robot?\" after unusual activity and answers every request so until it lifts; stop, do not retry (at [dict get $page url])"
    }
    return "infojobs.net served a page without its data at [dict get $page url] (title '[dict get $page title]')"
}

# ---- the page's data --------------------------------------------------------

# The dict inside `window.__INITIAL_PROPS__ = JSON.parse("...")`, or "" when
# the page carries none. The literal ends at the first `")` whose quote is not
# escaped; inside it every quote is escaped, so counting the backslashes before
# a candidate quote is enough.
proc ij_props {html} {
    set i [string first "window.__INITIAL_PROPS__" $html]
    if {$i < 0} { return "" }
    set open [string first "JSON.parse(\"" $html $i]
    if {$open < 0} { return "" }
    set start [expr {$open + 11}]
    set at [expr {$start + 1}]
    while {1} {
        set q [string first "\")" $html $at]
        if {$q < 0} { return "" }
        set n 0
        while {[string index $html [expr {$q - $n - 1}]] eq "\\"} { incr n }
        if {$n % 2 == 0} break
        set at [expr {$q + 1}]
    }
    set literal [string range $html $start $q]
    if {[catch {lindex [::json::json2dict "\[$literal\]"] 0} text]} { return "" }
    if {[catch {::json::json2dict $text} props]} { return "" }
    return $props
}

# A value from a nested dict, or "" when any key on the path is absent or the
# value is JSON null.
proc ij_get {d args} {
    foreach k $args {
        if {[catch {dict exists $d $k} ok] || !$ok} { return "" }
        set d [dict get $d $k]
    }
    if {$d eq "null"} { return "" }
    return $d
}

# ---- JSON output ------------------------------------------------------------

proc j_str {s}       { return [::json::write string $s] }
proc j_strornull {s} { return [expr {$s eq "" ? "null" : [::json::write string $s]}] }
proc j_intornull {v} { return [expr {[string is double -strict $v] ? $v : "null"}] }
proc j_strlist {l} {
    set out {}
    foreach s $l { lappend out [j_str $s] }
    return [::json::write array {*}$out]
}

# ---- fields both records carry ---------------------------------------------

# "//www.infojobs.net/<city>/<slug>/of-i<code>?applicationOrigin=..." -> the
# posting's https URL with the search's tracking query cut.
proc ij_posting_url {link} {
    regsub {\?.*$} $link "" link
    if {[string match "//*" $link]} { set link "https:$link" }
    if {[string match "/*" $link]} { set link "$::IJ_BASE$link" }
    return $link
}

proc ij_code_of {url} {
    if {[regexp {of-i([0-9a-f]{20,40})} $url -> code]} { return $code }
    return ""
}

# "2026-12-04T17:00:05Z" -> "2026-12-04" (the UTC date the site states).
proc ij_date {ts} {
    if {[regexp {^(\d{4}-\d{2}-\d{2})} $ts -> d]} { return $d }
    return ""
}

# A link the site writes protocol-relative, made absolute. Read, never visited.
proc ij_abs {link} {
    if {$link eq ""} { return "" }
    if {[string match "//*" $link]} { return "https:$link" }
    if {[string match "/*" $link]} { return "$::IJ_BASE$link" }
    return $link
}

# ---- text -------------------------------------------------------------------

proc ij_unescape {s} {
    set s [string map [list "&nbsp;" " " "&#160;" " " "&lt;" "<" "&gt;" ">" \
        "&quot;" "\"" "&#39;" "'" "&apos;" "'" "&mdash;" "—" "&ndash;" "–" \
        "&hellip;" "…" "&euro;" "€"] $s]
    while {[regexp -indices {&#([xX]?)([0-9a-fA-F]+);} $s whole hexIdx numIdx]} {
        set hex [string range $s {*}$hexIdx]
        set num [string range $s {*}$numIdx]
        set ch ""
        set code -1
        if {$hex ne ""} { scan $num %x code } elseif {[string is integer -strict $num]} { set code $num }
        if {$code > 0 && $code <= 0x10FFFF} { set ch [format %c $code] }
        set s [string replace $s [lindex $whole 0] [lindex $whole 1] $ch]
    }
    return [string map [list "&amp;" "&"] $s]
}

# A posting's description HTML as Markdown: paragraphs and line breaks kept,
# bold and italic marked, list items as "- ", headings as "##", links as
# [text](href). A description with no tags is plain text and passes through.
proc ij_markdown {html} {
    set t [string map [list "\r" ""] $html]
    if {![regexp {<[a-zA-Z/]} $t]} { return [string trim [ij_unescape $t]] }
    regsub -all {(?i)<br\s*/?>} $t "\n" t
    regsub -all {(?i)<(strong|b)\y[^>]*>\s*} $t "**" t
    regsub -all {(?i)\s*</(strong|b)>} $t "**" t
    regsub -all {(?i)<(em|i)\y[^>]*>\s*} $t "*" t
    regsub -all {(?i)\s*</(em|i)>} $t "*" t
    # Non-greedy from the first quantifier on: in a Tcl regex the first
    # quantifier sets the greediness of the whole expression.
    regsub -all {(?i)<a\y[^>]*?href="([^"]*?)"[^>]*?>(.*?)</a>} $t {[\2](\1)} t
    regsub -all {(?i)<h[1-6]\y[^>]*>} $t "\n\n## " t
    regsub -all {(?i)<li\y[^>]*>\s*} $t "\n- " t
    regsub -all {(?i)</(p|div|h[1-6]|ul|ol)>} $t "\n\n" t
    regsub -all {(?i)<(p|div|ul|ol)\y[^>]*>} $t "\n\n" t
    regsub -all {<[^>]+>} $t "" t
    set t [ij_unescape $t]
    # An empty bold pair is what an empty <strong></strong> leaves.
    set t [string map [list "****" ""] $t]
    regsub -all {[ \t]+\n} $t "\n" t
    regsub -all {\n[ \t]+} $t "\n" t
    regsub -all {\n- \n} $t "\n" t
    regsub -all {\n{3,}} $t "\n\n" t
    # List items sit one per line, not a paragraph apart.
    while {[regsub -all {(\n- [^\n]*)\n\n(?=- )} $t "\\1\n" t]} {}
    return [string trim $t]
}
