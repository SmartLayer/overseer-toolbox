# indeed.tcl - what pub-search-jobs and pub-parse-job share: the country-site
# host, the wait for a page's own data model, and the text helpers that turn
# Indeed's fields into the result rows.
#
# Both page types carry their data as JSON the page renders from: a search
# page in window.mosaic.providerData["mosaic-provider-jobcards"] (plus
# window._initialData for the total), a posting page in
# window._initialData.viewJobClientSideModel. One `eval` reads the fields a
# result needs out of that model and hands them back as a compact JSON string;
# the Tcl here shapes it. The country sites (es., uk., www. ...) render the same
# model, with the labels in the site's language.

package require json
package require json::write

# The envelope procs come from the harness, which defines them in every
# skill's sandbox. A run under plain tclsh has no harness, so source the one
# text they live in.
if {![llength [info commands envelope_ok]]} {
    source [file join [file dirname [info script]] .. .. .. lib envelope.tcl]
}
if {![llength [info commands log]]} {
    proc log {msg} { catch {puts stderr "  \[skill\] $msg"} }
}
::json::write indented 0
::json::write aligned 0

# How long a run waits for the page's model to appear after `nav` returns,
# polling once a second. A Cloudflare check page is waited out within this.
set ::INDEED_WAIT_SECS 30

# ---- input ----------------------------------------------------------------

# The country site: `www` is the US site, any other is the two-letter label
# Indeed puts in front of indeed.com (es, uk, au, de ...).
proc indeed_site {country} {
    set c [string tolower [string trim $country]]
    if {$c eq ""} { set c www }
    if {![regexp {^(www|[a-z]{2})$} $c]} {
        error "country must be www or a two-letter country-site label such as es, uk, au"
    }
    return "$c.indeed.com"
}

# Percent-encode a query value (UTF-8, unreserved characters pass).
proc indeed_qenc {s} {
    set out ""
    foreach byte [split [encoding convertto utf-8 $s] ""] {
        if {[regexp {[A-Za-z0-9._~-]} $byte]} {
            append out $byte
        } else {
            scan $byte %c code
            append out [format %%%02X [expr {$code & 0xff}]]
        }
    }
    return $out
}

# ---- waiting for the page -------------------------------------------------

# Poll the page with $js until it reports a settled page, for at most
# INDEED_WAIT_SECS. $js returns a JSON object whose `page` key is one of
#   ready    the model is present; the object carries the fields
#   gone     the server answered 404/410 (a posting that no longer exists)
#   signin   Indeed sent the browser to its sign-in page (secure.indeed.com/auth)
#   check    a Cloudflare check page (window._cf_chl_opt), still running
#   loading  document not complete yet
#   other    a complete page with no model: not one this skill knows
# Returns the decoded dict on ready/gone/signin. A check page that has not cleared,
# or a page that never carries the model, ends the run as a fault: an unopened
# page is never reported as an empty result.
proc indeed_wait {js what} {
    set last ""
    for {set i 0} {$i <= $::INDEED_WAIT_SECS} {incr i} {
        set raw [eval $js]
        if {[catch {::json::json2dict $raw} d]} {
            error "$what: the page answered something that is not JSON: [string range $raw 0 120]"
        }
        set page [dict get $d page]
        if {$page in {ready gone signin}} {
            if {$i > 0} { log "$what: $page after ${i}s (was $last)" }
            return $d
        }
        set last $page
        dwell 1
    }
    set title [dict_get_or $d title ""]
    set status [dict_get_or $d status 0]
    if {$last eq "check"} {
        error "$what: Indeed's check page (Cloudflare) had not cleared after $::INDEED_WAIT_SECS s (HTTP $status, title '$title')"
    }
    error "$what: the page carried no Indeed job data after $::INDEED_WAIT_SECS s (state $last, HTTP $status, title '$title', at [dict_get_or $d href ""])"
}

# The JS prelude both page readers start with: the document's HTTP status and
# the not-ready states. `READY` is the reader's own test that its model is in.
proc indeed_js_state {readyTest} {
    return [string map [list @READY@ $readyTest] {
      const ne=(performance.getEntriesByType('navigation')||[])[0]||{};
      const status=ne.responseStatus||0;
      const base={status:status,title:document.title,href:location.href};
      if(!(@READY@)){
        let page='other';
        if(/^secure\./.test(location.hostname)||location.pathname.startsWith('/auth')) page='signin';
        else if(window._cf_chl_opt) page='check';
        else if(status===404||status===410) page='gone';
        else if(document.readyState!=='complete') page='loading';
        return JSON.stringify(Object.assign({page:page},base));
      }
    }]
}

# ---- shaping --------------------------------------------------------------

# Indeed's pubDate is epoch milliseconds at midnight US Central time of the
# posting day, on every country site seen (05:00Z or 06:00Z), so its UTC date
# is the posting date. "" when absent.
proc indeed_date {ms} {
    if {![string is wide -strict $ms] || $ms <= 0} { return "" }
    return [clock format [expr {$ms / 1000}] -gmt 1 -format %Y-%m-%d]
}

# remoteWorkModel.type -> the workplace word a caller compares across sites.
proc indeed_workplace {type} {
    switch -- $type {
        ""            { return "" }
        null          { return "" }
        REMOTE_ALWAYS { return remote }
        REMOTE_HYBRID { return hybrid }
        default       { return [string tolower $type] }
    }
}

proc j_str {s}       { return [json::write string $s] }
proc j_strornull {s} { return [expr {$s eq "" || $s eq "null" ? "null" : [json::write string $s]}] }
proc j_bool {b}      { return [expr {$b eq "true" || $b eq "1" ? "true" : "false"}] }
proc j_numornull {n} { return [expr {[string is double -strict $n] ? $n : "null"}] }
proc j_strlist {l} {
    set out {}
    foreach s $l { if {$s ne "" && $s ne "null"} { lappend out [json::write string $s] } }
    return [json::write array {*}$out]
}

# A value from a decoded model dict, with JSON null read as absent.
proc dv {d key} {
    if {![dict exists $d $key]} { return "" }
    set v [dict get $d $key]
    return [expr {$v eq "null" ? "" : $v}]
}

# Decode HTML character references: numeric (decimal and hex) and the named
# ones job descriptions use.
proc indeed_entities {s} {
    set out ""
    while {[regexp -indices {&#([xX]?)([0-9a-fA-F]+);} $s whole hexIdx numIdx]} {
        append out [string range $s 0 [expr {[lindex $whole 0] - 1}]]
        set hex [string range $s {*}$hexIdx]
        set num [string range $s {*}$numIdx]
        set code -1
        if {$hex ne ""} { scan $num %x code } elseif {[string is integer -strict $num]} { set code $num }
        if {$code > 0 && $code <= 0x10FFFF} { append out [format %c $code] }
        set s [string range $s [expr {[lindex $whole 1] + 1}] end]
    }
    append out $s
    return [string map {&nbsp; " " &lt; < &gt; > &quot; \" &apos; ' &#39; ' &ndash; – &mdash; — &hellip; … &rsquo; ’ &lsquo; ‘ &rdquo; ” &ldquo; “ &bull; • &euro; € &pound; £ &amp; &} $out]
}

# A posting's sanitized description HTML -> Markdown: paragraphs and line
# breaks, bullets and numbered lists, headings, bold and italic, links.
proc indeed_markdown {html} {
    set t $html
    regsub -all {\s+} $t " " t
    regsub -all {(?i)<br\s*/?>} $t "\n" t
    regsub -all {(?i)<h[1-6]\y[^>]*>\s*} $t "\n\n### " t
    regsub -all {(?i)\s*</h[1-6]>} $t "\n\n" t
    # Ordered lists number their items, list by list so numbering restarts.
    # Index slicing rather than one regex: in a Tcl regex the first quantifier
    # sets the greediness of the whole expression, so `<ol[^>]*>(.*?)</ol>`
    # would run from the first list to the last.
    set from 0
    while {[set i [string first "<ol" [string tolower $t] $from]] >= 0} {
        set gt [string first ">" $t $i]
        set end [string first "</ol>" [string tolower $t] $gt]
        if {$gt < 0 || $end < 0} break
        set body [string range $t [expr {$gt + 1}] [expr {$end - 1}]]
        set n 0
        set out ""
        foreach part [lrange [split [regsub -all {(?i)<li\y[^>]*>\s*} $body \x01] \x01] 1 end] {
            append out "\n[incr n]. $part"
        }
        set t [string replace $t $i [expr {$end + 4}] "\n$out\n\n"]
        set from [expr {$i + [string length $out]}]
    }
    regsub -all {(?i)<li\y[^>]*>\s*} $t "\n- " t
    regsub -all {(?i)</?(ul|ol)\y[^>]*>} $t "\n\n" t
    regsub -all {(?i)</?(p|div|section|table|tr)\y[^>]*>} $t "\n\n" t
    regsub -all {(?i)</(li|td|th)>} $t "" t
    regsub -all {(?i)<(b|strong)\y[^>]*>\s*} $t "**" t
    regsub -all {(?i)\s*</(b|strong)>} $t "**" t
    regsub -all {(?i)<(i|em)\y[^>]*>\s*} $t "*" t
    regsub -all {(?i)\s*</(i|em)>} $t "*" t
    regsub -all {(?i)<a\y[^>]*href="(https?://[^"]+)"[^>]*>([^<]*)</a>} $t {[\2](\1)} t
    regsub -all {<[^>]*>} $t "" t
    set t [indeed_entities $t]
    regsub -all {\*\*\*\*} $t "" t
    set lines {}
    foreach line [split $t "\n"] {
        set line [string trim $line]
        if {$line in {- * **}} { set line "" }
        lappend lines $line
    }
    set t [join $lines "\n"]
    regsub -all {\n{3,}} $t "\n\n" t
    return [string trim $t]
}
