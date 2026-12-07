#!/bin/sh
# the next line restarts under the newest tclsh available \
exec "$(command -v tclsh9.0 || command -v tclsh)" "$0" "$@"
# Keyword job search on infojobs.net (Spain), read signed out.
#
# Serialiser path:
#   browser-serialiser infojobs.net/pub-search-jobs '{"keywords":"inteligencia artificial","maxPages":3}'
#   browser-serialiser infojobs.net/pub-search-jobs '{"keywords":"inteligencia artificial","sort":"date","since":"2026-11-30","province":"madrid","teleworking":"remote","maxPages":5}'
#
# Direct path (offline parser test against a saved search page):
#   ./pub-search-jobs.tcl <search-page.html>
#
# The source is the site's own search page, /ofertas-trabajo, about 20 offers a
# page. Each card in its data carries the full description as plain text.

source [file join [file dirname [info script]] lib infojobs.tcl]

# Caller-facing values -> the site's own query values.
set ::IJ_SORT        {date PUBLICATION_DATE relevance RELEVANCE}
set ::IJ_TELEWORKING {onsite 1 remote 2 hybrid 3 unspecified 4}

# Province slug -> the site's province id. The slugs are the site's own
# semantic links (/ofertas-trabajo/<slug>); the ids are what its province
# filter sends (provinceIds=<id>). Copied from aggregation.province on
# https://www.infojobs.net/ofertas-trabajo, 2026-12-07; ids 2-53 are
# Spain's provinces, 1 is "Otro País". The site's echo of the filter is checked on every run,
# so an id here that the site no longer honours faults rather than passing.
# A foreign region goes by its numeric id.
set ::IJ_PROVINCES {
    otro-pais 1  alava-araba 2  albacete 3  alicante-alacant 4  almeria 5
    asturias 6  avila 7  badajoz 8  barcelona 9  burgos 10  caceres 11
    cadiz 12  cantabria 13  castellon-castello 14  ceuta 15  ciudad-real 16
    cordoba 17  cuenca 18  girona 19  las-palmas 20  granada 21
    guadalajara 22  guipuzcoa-gipuzkoa 23  huelva 24  huesca 25
    islas-baleares-illes-balears 26  jaen 27  a-coruna 28  la-rioja 29
    leon 30  lleida 31  lugo 32  madrid 33  malaga 34  melilla 35
    murcia 36  navarra 37  ourense 38  palencia 39  pontevedra 40
    salamanca 41  segovia 42  sevilla 43  soria 44  tarragona 45
    santa-cruz-de-tenerife 46  teruel 47  toledo 48  valencia-valencia 49
    valladolid 50  vizcaya-bizkaia 51  zamora 52  zaragoza 53
}

set ::IJ_KEYS {keywords sort since province teleworking start maxPages}

# The caller's argument is a JSON object, and it states how many pages to read.
proc ij_args {raw} {
    set raw [string trim $raw]
    if {[string index $raw 0] ne "\{"} {
        error "pass a JSON object naming the search and maxPages, the number of pages to read"
    }
    set a [dict create keywords "" sort "" since "" province {} teleworking {} start 1 maxPages ""]
    if {[catch {::json::json2dict $raw} in]} { error "arguments are not JSON: $in" }
    dict for {k v} $in {
        if {$k ni $::IJ_KEYS} { error "'$k' is not a job-search key ([join $::IJ_KEYS {, }])" }
        dict set a $k $v
    }
    if {[dict get $a maxPages] eq ""} {
        error "maxPages is required: say how many pages to read (InfoJobs serves about 20 offers a page)"
    }
    set sort [dict get $a sort]
    if {$sort ne "" && ![dict exists $::IJ_SORT $sort]} {
        error "sort must be one of: [dict keys $::IJ_SORT]"
    }
    set since [dict get $a since]
    if {$since ne ""} {
        if {![regexp {^\d{4}-\d{2}-\d{2}$} $since]} { error "since must be a date, YYYY-MM-DD" }
        if {$sort eq "relevance"} { error "since applies to a search sorted by date; drop sort or set it to date" }
        dict set a sort date
    }
    set ids {}
    foreach p [dict get $a province] {
        set p [string tolower $p]
        if {[string is integer -strict $p] && $p > 0} {
            lappend ids $p
        } elseif {[dict exists $::IJ_PROVINCES $p]} {
            lappend ids [dict get $::IJ_PROVINCES $p]
        } else {
            error "province '$p' is neither a province id nor one of the site's province slugs (e.g. madrid, barcelona, valencia-valencia, vizcaya-bizkaia)"
        }
    }
    dict set a provinceIds $ids
    set tw {}
    foreach w [dict get $a teleworking] {
        if {![dict exists $::IJ_TELEWORKING $w]} {
            error "teleworking takes one or a list of: [dict keys $::IJ_TELEWORKING]"
        }
        lappend tw [dict get $::IJ_TELEWORKING $w]
    }
    dict set a teleworkingIds $tw
    foreach k {start maxPages} {
        if {![string is integer -strict [dict get $a $k]] || [dict get $a $k] < 1} {
            error "$k must be a positive integer"
        }
    }
    return $a
}

# Percent-encode a query value: unreserved characters pass, the rest (space
# included) become %XX of their UTF-8 bytes.
proc ij_qcomp {s} {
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

proc ij_search_url {a page} {
    set pairs {}
    if {[dict get $a keywords] ne ""} { lappend pairs "keyword=[ij_qcomp [dict get $a keywords]]" }
    foreach id [dict get $a provinceIds] { lappend pairs "provinceIds=$id" }
    foreach id [dict get $a teleworkingIds] { lappend pairs "teleworkingIds=$id" }
    if {[dict get $a sort] ne ""} { lappend pairs "sortBy=[dict get $::IJ_SORT [dict get $a sort]]" }
    if {$page > 1} { lappend pairs "page=$page" }
    set q [join $pairs &]
    return "$::IJ_BASE/ofertas-trabajo[expr {$q eq "" ? "" : "?$q"}]"
}

# A number as the site's card prints it (es-ES): grouped with "." from five
# digits up, a decimal comma.
proc ij_num {n} {
    if {![string is double -strict $n]} { return $n }
    if {$n == int($n)} {
        set s [expr {int($n)}]
        if {[string length $s] >= 5} {
            set s [string reverse [regsub -all {(\d{3})(?=\d)} [string reverse $s] {\1.}]]
        }
        return $s
    }
    set s [string trimright [format %.2f $n] 0]
    return [string map {. ,} $s]
}

# The card's salary as the card prints it: "30.000 € - 36.000 € Bruto/año",
# or "Más de 28.000 €" with no upper bound; "" when the card shows none. The
# site's card component prints "Bruto" for every period and type.
proc ij_card_salary {s} {
    if {$s eq "" || $s eq "null"} { return "" }
    set min [ij_get $s range min]
    set max [ij_get $s range max]
    set cur [ij_get $s currency]
    set sym [expr {$cur eq "EUR" || $cur eq "" ? "€" : $cur}]
    if {$min eq "" && $max eq ""} { return "" }
    if {$max eq ""} { return "Más de [ij_num $min] $sym" }
    set per [ij_get $s period]
    set label [dict get [dict create YEAR año MONTH mes HOUR hora] $per]
    return "[ij_num $min] $sym - [ij_num $max] $sym Bruto/$label"
}

# One offer from the search data -> a row.
proc ij_card {o province} {
    set sal [ij_card_salary [ij_get $o salary]]
    return [::json::write object \
        job_id      [j_str [ij_get $o code]] \
        url         [j_str [ij_posting_url [ij_get $o link]]] \
        title       [j_str [ij_get $o title]] \
        company     [j_strornull [ij_get $o companyName]] \
        city        [j_strornull [ij_get $o city]] \
        province    [j_strornull $province] \
        posted_date [j_strornull [ij_date [ij_get $o publishedAt]]] \
        salary      [j_strornull $sal] \
        contract    [j_strornull [ij_get $o contractType]] \
        workday     [j_strornull [ij_get $o workday]] \
        teleworking [j_strornull [ij_get $o teleworking]] \
        flags       [j_strlist [ij_get $o upsellings]] \
        description [j_strornull [string trim [ij_get $o description]]]]
}

# The site's echo of a filter (a list of ids) against what was asked.
proc ij_same_ids {asked echoed} {
    return [expr {[lsort -unique $asked] eq [lsort -unique $echoed]}]
}

# Page from `start` until the site's list ends, a card is older than `since`,
# or maxPages is spent.
proc ij_run_search {a} {
    set rows {}
    set seen [dict create]
    set page [dict get $a start]
    set pages 0
    set more 0
    set stopped end
    set total ""
    set province ""
    set sortedBy ""
    while {1} {
        if {$pages >= [dict get $a maxPages]} { set more 1; set stopped maxPages; break }
        set url [ij_search_url $a $page]
        # A page that does not open ends the read; on a later page the rows
        # already read are kept and the caller resumes at this page.
        if {[catch {ij_open $url} p]} {
            if {$pages == 0} { error $p }
            log "page=$page $p"
            set more 1; set stopped $p; break
        }
        if {[dict get $p kind] ne "props"} {
            if {$pages == 0} { error [ij_unread $p] }
            set stopped [ij_unread $p]
            log $stopped
            set more 1
            break
        }
        set props [ij_props [dict get $p html]]
        if {$props eq "" || ![dict exists $props offers]} {
            if {$pages == 0} { error "the search page at $url carried no offer data" }
            set stopped "the search page at $url carried no offer data"
            log $stopped
            set more 1; break
        }
        if {$pages == 0} {
            foreach {key what} {provinceIds province teleworkingIds teleworking} {
                set asked [dict get $a $key]
                set echoed [ij_get $props search $key]
                if {![ij_same_ids $asked $echoed]} {
                    error "the site did not apply $what [join $asked ,] (it echoed '[join $echoed ,]')"
                }
            }
            # A card names its city only. Filtered on one province, every card
            # is in it, by the site's own filter.
            set provs [ij_get $props overview provinces]
            if {[llength [dict get $a provinceIds]] == 1 && [llength $provs] == 1} {
                set province [ij_get [lindex $provs 0] value]
            }
            set total [ij_get $props overview totalElements]
            set sortedBy [ij_get $props navigation sortedBy]
        }
        incr pages
        set offers [ij_get $props offers]
        set fresh 0
        set older 0
        set last ""
        foreach o $offers {
            set code [ij_get $o code]
            set d [ij_date [ij_get $o publishedAt]]
            set last $d
            if {[dict get $a since] ne "" && $d ne "" && [string compare $d [dict get $a since]] < 0} {
                incr older
                continue
            }
            if {[dict exists $seen $code]} continue
            dict set seen $code 1
            lappend rows [ij_card $o $province]
            incr fresh
        }
        log "page=$page cards=[llength $offers] kept=$fresh older=$older total=$total"
        # Sorted by date, the list is newest first: once its last card on a
        # page is older than `since`, the pages after it are older still.
        if {[dict get $a since] ne "" && $last ne "" && [string compare $last [dict get $a since]] < 0} {
            set stopped since
            break
        }
        set next [ij_get $props navigation next]
        if {$next eq "" || ![string is integer -strict $next] || $next <= $page} { break }
        set page $next
    }
    set tw {}
    foreach w [dict get $a teleworking] { lappend tw [j_str $w] }
    set pv {}
    foreach v [dict get $a province] { lappend pv [j_str $v] }
    set sorts [dict create PUBLICATION_DATE date RELEVANCE relevance]
    set sortOut [expr {[dict exists $sorts $sortedBy] ? [dict get $sorts $sortedBy] : $sortedBy}]
    set result [::json::write object \
        query [::json::write object \
            keywords    [j_strornull [dict get $a keywords]] \
            sort        [j_strornull $sortOut] \
            since       [j_strornull [dict get $a since]] \
            province    [::json::write array {*}$pv] \
            teleworking [::json::write array {*}$tw]] \
        total   [j_intornull $total] \
        pages   $pages \
        count   [llength $rows] \
        stopped_by [j_str $stopped] \
        results [::json::write array {*}$rows]]
    return [dict create result $result cursor [expr {$more ? $page : ""}] hasMore $more]
}

proc serialiser_run {skillArgs} {
    if {[catch {ij_run_search [ij_args [lindex $skillArgs 0]]} r]} {
        emit [envelope_fault $r]
        return
    }
    emit [envelope_ok $r]
}

# Skipped when sourced as a serialiser skill.
if {[info exists argv0] && [file tail [info script]] eq [file tail $argv0]} {
    if {[llength $argv] != 1} {
        puts stderr "Usage: pub-search-jobs.tcl <search-page.html>"
        exit 1
    }
    fconfigure stdout -encoding utf-8
    set f [open [lindex $argv 0] r]; fconfigure $f -encoding utf-8
    set html [read $f]; close $f
    set props [ij_props $html]
    if {$props eq ""} { puts stderr "no __INITIAL_PROPS__ data in [lindex $argv 0]"; exit 1 }
    puts "total=[ij_get $props overview totalElements] navigation=[ij_get $props navigation]"
    foreach o [ij_get $props offers] { puts [ij_card $o ""] }
}
