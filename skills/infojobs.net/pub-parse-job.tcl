#!/bin/sh
# the next line restarts under the newest tclsh available \
exec "$(command -v tclsh9.0 || command -v tclsh)" "$0" "$@"
# Read one infojobs.net posting, signed out.
#
# Serialiser path:
#   browser-serialiser infojobs.net/pub-parse-job https://www.infojobs.net/<city>/<slug>/of-i<code>
#
# Direct path (offline parser test against a saved posting page):
#   ./pub-parse-job.tcl <posting-page.html>
#
# The posting page carries the offer as data (props.offer). A posting that no
# longer takes applications, and a code the site does not know, both redirect
# to /candidate/offer-no-accesible/, which carries the title and a notice only.

source [file join [file dirname [info script]] lib infojobs.tcl]

# props.offer -> the record.
proc ij_posting {o url} {
    set langs {}
    foreach l [ij_get $o requiredLanguages] {
        # A language entry is a dict in the site's data; keep it readable
        # whatever its keys, as "language (level)" where both are present.
        set name [ij_get $l language]
        if {$name eq ""} { set name [ij_get $l name] }
        set level [ij_get $l level]
        if {$name eq ""} { set name $l; set level "" }
        lappend langs [expr {$level eq "" ? $name : "$name ($level)"}]
    }
    set skills {}
    foreach s [ij_get $o requiredSkills] {
        set n [ij_get $s name]
        lappend skills [expr {$n eq "" ? $s : $n}]
    }
    set studies [ij_get $o minimumStudies level]
    if {[ij_get $o minimumStudies ongoingStudy] eq "true" && $studies ne ""} {
        append studies " (en curso)"
    }
    set requirements [::json::write object \
        studies    [j_strornull $studies] \
        experience [j_strornull [ij_get $o minimumExperience]] \
        minimum    [j_strornull [ij_markdown [ij_get $o minimumRequirements]]] \
        desired    [j_strornull [ij_markdown [ij_get $o desiredRequirements]]] \
        languages  [j_strlist $langs] \
        skills     [j_strlist $skills] \
        resident_in [j_strornull [ij_get $o residentIn]]]
    set benefits {}
    foreach b [ij_get $o socialBenefits] {
        set n [ij_get $b name]
        if {$n eq ""} { set n [ij_get $b label] }
        lappend benefits [expr {$n eq "" ? $b : $n}]
    }
    # The posting prints "Salario no disponible" where it states none; the
    # record says null, as the search card does.
    set salary [ij_get $o salary]
    if {[string equal -nocase $salary "Salario no disponible"]} { set salary "" }
    return [::json::write object \
        job_id        [j_str [ij_get $o offerCode]] \
        url           [j_str $url] \
        title         [j_str [ij_get $o title]] \
        company       [j_strornull [ij_get $o companyName]] \
        company_url   [j_strornull [ij_abs [ij_get $o companyUrl]]] \
        city          [j_strornull [ij_get $o location city]] \
        province      [j_strornull [ij_get $o location province label]] \
        posted_date   [j_strornull [ij_date [ij_get $o publishedAt]]] \
        salary        [j_strornull $salary] \
        contract      [j_strornull [ij_get $o contract type]] \
        workday       [j_strornull [ij_get $o contract workday]] \
        teleworking   [j_strornull [ij_get $o remoteWork]] \
        category      [j_strornull [ij_get $o category name]] \
        subcategory   [j_strornull [ij_get $o subCategory name]] \
        level         [j_strornull [ij_get $o level]] \
        vacancies     [j_intornull [ij_get $o numberOfVacancies]] \
        applicants    [j_intornull [ij_get $o applies]] \
        industry      [j_strornull [ij_get $o industryType]] \
        contract_duration [j_strornull [ij_get $o contractDuration]] \
        working_hours [j_strornull [ij_get $o workingHours]] \
        benefits      [j_strlist $benefits] \
        reference     [j_strornull [ij_get $o referenceCode]] \
        requirements  $requirements \
        description   [j_str [ij_markdown [ij_get $o description]]]]
}

proc ij_run_parse {arg} {
    # A URL, not a bare code: the site serves a posting under any path that
    # ends in its code and names that path as the page's own, so a code alone
    # gives no real address to report.
    set code [ij_code_of $arg]
    if {$code eq "" || ![regexp {^https?://www\.infojobs\.net/[^/]+/[^/]+/of-i[0-9a-f]+} $arg]} {
        error "pass a posting URL, https://www.infojobs.net/<city>/<slug>/of-i<code> (a search result's url)"
    }
    set url [ij_posting_url $arg]
    set p [ij_open $url]
    switch -- [dict get $p kind] {
        gone {
            set t [dict get $p title]
            regsub {^InfoJobs - } $t "" t
            error "removed: the posting is gone; infojobs.net shows '[dict get $p notice]' for '$t' ($code)"
        }
        props {}
        default { error [ij_unread $p] }
    }
    set props [ij_props [dict get $p html]]
    set o [ij_get $props offer]
    if {$o eq ""} { error "the posting page at [dict get $p url] carried no offer data" }
    return [dict create result [ij_posting $o [ij_posting_url [dict get $p url]]]]
}

proc serialiser_run {skillArgs} {
    set arg [string trim [lindex $skillArgs 0]]
    if {$arg eq ""} {
        emit [envelope_fault "Usage: infojobs.net/pub-parse-job https://www.infojobs.net/<city>/<slug>/of-i<code>"]
        return
    }
    if {[catch {ij_run_parse $arg} r]} {
        emit [envelope_fault $r]
        return
    }
    emit [envelope_ok $r]
}

# Skipped when sourced as a serialiser skill.
if {[info exists argv0] && [file tail [info script]] eq [file tail $argv0]} {
    if {[llength $argv] != 1} {
        puts stderr "Usage: pub-parse-job.tcl <posting-page.html>"
        exit 1
    }
    fconfigure stdout -encoding utf-8
    set f [open [lindex $argv 0] r]; fconfigure $f -encoding utf-8
    set html [read $f]; close $f
    set o [ij_get [ij_props $html] offer]
    if {$o eq ""} { puts stderr "no offer data in [lindex $argv 0]"; exit 1 }
    set u ""
    regexp {<link rel="canonical" href="([^"]+)"} $html -> u
    puts [ij_posting $o $u]
}
