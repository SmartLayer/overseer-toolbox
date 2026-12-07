# himalayas.tcl - what the two job actions share: reading the site's JSON API
# through a navigation, a job record as the row both actions emit, and the
# description's HTML as Markdown.
#
# The API (https://himalayas.app/docs/remote-jobs-api) is reached by `nav` to
# its URL. Chromium shows the JSON as the document, `body > pre` holds the raw
# text, and the navigation timing entry holds the HTTP status, so a 404 or 410
# is read as an answer rather than lost.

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

set ::HL_BASE "https://himalayas.app"

# ---- fetching ---------------------------------------------------------------

# One line of facts, then the body: status, readyState, content type, title.
set ::HL_READ {(() => {
  const n = performance.getEntriesByType('navigation')[0] || {};
  const pre = document.querySelector('body > pre');
  const clean = s => String(s || '').replace(/[\t\n\r]/g, ' ');
  return [n.responseStatus || 0, document.readyState, clean(document.contentType),
          clean(document.title)].join('\t') + '\n' + (pre ? pre.textContent : '');
})()}

# Navigate to an API URL and return {status <code> data <dict>}. The body is
# read until it parses: a body read before the document finished arrives cut
# short, and a cut body must never pass for a complete answer. A Cloudflare
# check page is waited out. Raises when no parsable answer arrives.
proc hl_fetch {url} {
    for {set attempt 1} {$attempt <= 2} {incr attempt} {
        nav $url --wait 1
        set term [dict get [state] terminal]
        if {$term ne ""} { error "the site stopped the run ($term) at $url" }
        set last ""
        for {set i 0} {$i < 20} {incr i} {
            set raw [eval $::HL_READ]
            set nl [string first "\n" $raw]
            lassign [split [string range $raw 0 [expr {$nl - 1}]] \t] status ready ctype title
            set body [string range $raw [expr {$nl + 1}] end]
            set last "status $status, $ctype, title '$title'"
            if {$title eq "Just a moment..."} { dwell 1; continue }
            if {$ctype ne "application/json"} {
                if {$ready ne "complete"} { dwell 1; continue }
                error "not a JSON answer from $url ($last): [string range $body 0 120]"
            }
            if {![catch {::json::json2dict $body} data] && [string index [string trim $body] 0] eq "\{"} {
                return [dict create status $status data $data]
            }
            if {$ready eq "complete" && $i >= 2} break
            dwell 1
        }
        log "attempt $attempt: no parsable body from $url ($last)"
    }
    error "no complete JSON from $url after 2 loads ($last)"
}

# ---- URL building -----------------------------------------------------------

# Percent-encode a query or path component: unreserved characters pass, every
# other byte of its UTF-8 becomes %XX (so a "/" in keywords stays inside the
# value).
proc hl_qcomp {s} {
    set out ""
    foreach ch [split $s ""] {
        if {[regexp {[A-Za-z0-9._~-]} $ch]} { append out $ch; continue }
        foreach byte [split [encoding convertto utf-8 $ch] ""] {
            scan $byte %c code
            append out [format %%%02X [expr {$code & 0xff}]]
        }
    }
    return $out
}

# ---- the job row --------------------------------------------------------------

proc hl_get {d key} {
    if {[dict exists $d $key]} {
        set v [dict get $d $key]
        if {$v ne "null"} { return $v }
    }
    return ""
}
proc hl_str {s}       { return [json::write string $s] }
proc hl_strornull {s} { return [expr {$s eq "" ? "null" : [json::write string $s]}] }
proc hl_num {v} {
    if {$v ne "" && [string is double -strict $v]} { return $v }
    return null
}
proc hl_strarr {l} {
    set out {}
    foreach v $l { lappend out [json::write string $v] }
    return [json::write array {*}$out]
}
proc hl_numarr {l} {
    set out {}
    foreach v $l { if {[string is double -strict $v]} { lappend out $v } }
    return [json::write array {*}$out]
}

# Unix seconds -> YYYY-MM-DD in UTC; "" when absent.
proc hl_date {secs} {
    if {![string is wide -strict $secs]} { return "" }
    return [clock format $secs -gmt 1 -format %Y-%m-%d]
}

# The company slug and the job slug of a posting address.
proc hl_slugs {url} {
    if {[regexp {/companies/([^/?#]+)/jobs/([^/?#]+)} $url -> c s]} { return [list $c $s] }
    return {}
}

# One API job object -> the row both actions emit (a JSON object string).
proc hl_job_json {j {extra {}}} {
    set guid [hl_get $j guid]
    set slug [hl_get $j companySlug]
    if {$slug eq ""} { set slug [lindex [hl_slugs $guid] 0] }
    set min [hl_get $j minSalary]
    set max [hl_get $j maxSalary]
    if {$min eq "" && $max eq ""} {
        set salary null
    } else {
        set salary [json::write object \
            min      [hl_num $min] \
            max      [hl_num $max] \
            currency [hl_strornull [hl_get $j currency]] \
            period   [hl_strornull [hl_get $j salaryPeriod]]]
    }
    return [json::write object \
        job_id                 [hl_str $guid] \
        url                    [hl_str $guid] \
        title                  [hl_str [hl_get $j title]] \
        company                [hl_str [hl_get $j companyName]] \
        company_slug           [hl_strornull $slug] \
        location_restrictions  [hl_strarr [hl_get $j locationRestrictions]] \
        timezone_restrictions  [hl_numarr [hl_get $j timezoneRestrictions]] \
        seniority              [hl_strarr [hl_get $j seniority]] \
        employment_type        [hl_strornull [hl_get $j employmentType]] \
        categories             [hl_strarr [hl_get $j categories]] \
        salary                 $salary \
        updated_date           [hl_strornull [hl_date [hl_get $j pubDate]]] \
        expiry_date            [hl_strornull [hl_date [hl_get $j expiryDate]]] \
        {*}$extra \
        excerpt                [hl_str [hl_get $j excerpt]] \
        description            [hl_str [hl_markdown [hl_get $j description]]] \
        application_link       [hl_strornull [hl_get $j applicationLink]]]
}

# ---- HTML -> Markdown -----------------------------------------------------------
#
# The description is sanitized HTML: p, div, h3-h5, ul/ol/li, strong/b, em/i,
# a, br, img. It is parsed into a tree, then rendered, so an inline marker can
# be wrapped around its trimmed content and a list item knows its depth.

proc hl_unescape {s} {
    set out ""
    while {[regexp -indices {&#([xX]?)([0-9a-fA-F]+);} $s whole hexIdx numIdx]} {
        append out [string range $s 0 [expr {[lindex $whole 0] - 1}]]
        set num [string range $s {*}$numIdx]
        set code -1
        if {[string range $s {*}$hexIdx] ne ""} {
            scan $num %x code
        } elseif {[string is integer -strict $num]} {
            scan $num %d code
        }
        if {$code > 0 && $code <= 0x10FFFF} { append out [format %c $code] }
        set s [string range $s [expr {[lindex $whole 1] + 1}] end]
    }
    append out $s
    return [string map {&nbsp; " " &lt; < &gt; > &quot; \" &apos; ' &#39; ' &amp; &} $out]
}

proc hl_attr {attrs name} {
    if {[regexp -nocase "(?:^|\\s)$name\\s*=\\s*\"(\[^\"\]*)\"" $attrs -> v]} { return [hl_unescape $v] }
    if {[regexp -nocase "(?:^|\\s)$name\\s*=\\s*'(\[^'\]*)'" $attrs -> v]} { return [hl_unescape $v] }
    return ""
}

# HTML -> a tree of nodes: {#text <string>} or {<tag> <attrs> <children>}.
proc hl_tree {html} {
    set void {br img hr wbr}
    # The stack holds open elements as {tag attrs children}; index 0 is the root.
    set stack [list [list #root "" {}]]
    set pos 0
    set n [string length $html]
    while {$pos < $n} {
        set lt [string first "<" $html $pos]
        if {$lt < 0} { set lt $n }
        if {$lt > $pos} {
            set top [lindex $stack end]
            lset stack end 2 [linsert [lindex $top 2] end [list #text [string range $html $pos [expr {$lt - 1}]]]]
        }
        if {$lt >= $n} break
        if {[string range $html $lt [expr {$lt + 3}]] eq "<!--"} {
            set e [string first "-->" $html $lt]
            set pos [expr {$e < 0 ? $n : $e + 3}]
            continue
        }
        set gt [string first ">" $html $lt]
        if {$gt < 0} { set gt $n }
        set tag [string range $html $lt $gt]
        set pos [expr {$gt + 1}]
        if {![regexp {^<\s*(/?)\s*([A-Za-z][A-Za-z0-9]*)([^>]*?)(/?)\s*>?$} $tag -> close name attrs selfclose]} {
            # A stray "<" that opens no tag is text.
            set top [lindex $stack end]
            lset stack end 2 [linsert [lindex $top 2] end [list #text $tag]]
            continue
        }
        set name [string tolower $name]
        if {$close eq "/"} {
            # Close up to the matching open element; a close with no match is dropped.
            set k -1
            for {set i [expr {[llength $stack] - 1}]} {$i > 0} {incr i -1} {
                if {[lindex $stack $i 0] eq $name} { set k $i; break }
            }
            if {$k < 0} continue
            while {[llength $stack] > $k} {
                set node [lindex $stack end]
                set stack [lrange $stack 0 end-1]
                lset stack end 2 [linsert [lindex $stack end 2] end $node]
            }
            continue
        }
        set node [list $name $attrs {}]
        if {$selfclose eq "/" || $name in $void} {
            lset stack end 2 [linsert [lindex $stack end 2] end $node]
        } else {
            lappend stack $node
        }
    }
    while {[llength $stack] > 1} {
        set node [lindex $stack end]
        set stack [lrange $stack 0 end-1]
        lset stack end 2 [linsert [lindex $stack end 2] end $node]
    }
    return [lindex $stack 0 2]
}

proc hl_md_children {children depth} {
    set out ""
    foreach c $children { append out [hl_md_node $c $depth] }
    return $out
}

# Wrap inline content in a marker, keeping its outer whitespace outside so
# "<strong> Role </strong>" reads " **Role** ", not "** Role **".
proc hl_md_wrap {marker inner} {
    set t [string trim $inner]
    if {$t eq "" || [string first "\n\n" $t] >= 0} { return $inner }
    # Already wrapped by a nested element of the same kind (<b><strong>).
    set m [string length $marker]
    if {[string length $t] > 2 * $m && [string range $t 0 $m-1] eq $marker
            && [string range $t end-[expr {$m - 1}] end] eq $marker} { return $inner }
    regexp {^(\s*)} $inner -> lead
    regexp {(\s*)$} $inner -> trail
    return "$lead$marker$t$marker$trail"
}

proc hl_md_list {node depth} {
    lassign $node tag attrs children
    set items {}
    set k 0
    foreach c $children {
        if {[lindex $c 0] ne "li"} {
            # Text between items is whitespace; anything else is kept as an item.
            if {[lindex $c 0] eq "#text"} continue
        }
        incr k
        if {$tag eq "ol"} { set marker "$k. " } else { set marker "- " }
        set pad [string repeat " " [string length $marker]]
        set body [string trim [hl_md_children [lindex $c 2] [expr {$depth + 1}]]]
        if {[lindex $c 0] ne "li"} { set body [string trim [hl_md_node $c [expr {$depth + 1}]]] }
        regsub -all {\n\n\n+} $body "\n\n" body
        set lines {}
        foreach line [split $body "\n"] {
            lappend lines [expr {$line eq "" ? "" : "$pad$line"}]
        }
        lappend items "$marker[string trimleft [join $lines "\n"]]"
    }
    if {$depth > 0} { return "\n[join $items "\n"]\n" }
    return "\n\n[join $items "\n"]\n\n"
}

proc hl_md_node {node depth} {
    set tag [lindex $node 0]
    if {$tag eq "#text"} {
        regsub -all {\s+} [hl_unescape [lindex $node 1]] " " t
        return $t
    }
    lassign $node tag attrs children
    switch -- $tag {
        p - div - section - article - blockquote - header - footer - table - tr {
            set inner [string trim [hl_md_children $children $depth]]
            if {$inner eq ""} { return "\n\n" }
            if {$tag eq "blockquote"} { set inner "> [string map [list "\n" "\n> "] $inner]" }
            return "\n\n$inner\n\n"
        }
        h1 - h2 - h3 - h4 - h5 - h6 {
            set inner [string trim [hl_md_children $children $depth]]
            regsub -all {\s*\n\s*} $inner " " inner
            regsub -all {^\*\*(.*)\*\*$} $inner {\1} inner
            if {$inner eq ""} { return "\n\n" }
            return "\n\n[string repeat # [string index $tag 1]] $inner\n\n"
        }
        ul - ol   { return [hl_md_list $node $depth] }
        li        { return "\n- [string trim [hl_md_children $children $depth]]\n" }
        br        { return "\n" }
        hr        { return "\n\n---\n\n" }
        strong - b { return [hl_md_wrap ** [hl_md_children $children $depth]] }
        em - i    { return [hl_md_wrap * [hl_md_children $children $depth]] }
        a {
            set inner [hl_md_children $children $depth]
            set text [string trim $inner]
            set href [hl_attr $attrs href]
            if {$href eq "" || [string match "#*" $href] || [string match -nocase "javascript:*" $href]} { return $inner }
            if {$text eq ""} { return "<$href>" }
            if {$text eq $href} { return "<$href>" }
            regexp {^(\s*)} $inner -> lead
            regexp {(\s*)$} $inner -> trail
            return "$lead\[$text\]($href)$trail"
        }
        img {
            set src [hl_attr $attrs src]
            if {$src eq ""} { return "" }
            return "!\[[hl_attr $attrs alt]\]($src)"
        }
        script - style { return "" }
        default   { return [hl_md_children $children $depth] }
    }
}

proc hl_markdown {html} {
    if {$html eq ""} { return "" }
    set md [hl_md_children [hl_tree $html] 0]
    set lines {}
    foreach line [split $md "\n"] { lappend lines [string trimright $line] }
    set md [join $lines "\n"]
    # A paragraph's first line can carry the space that preceded it in the source.
    regsub -all {\n\n +([^ \-0-9])} $md "\n\n\\1" md
    regsub -all {([^ \n])  +} $md {\1 } md
    # Two bold runs side by side (<b>a</b><b>b</b>) read as one.
    regsub -all {\*\*\*\*} $md "" md
    regsub -all {\n{3,}} $md "\n\n" md
    return [string trim $md]
}
