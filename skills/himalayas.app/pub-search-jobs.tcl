#!/usr/bin/env tclsh
# Keyword job search on Himalayas, read signed out from the site's documented
# search API (/jobs/api/search), 20 jobs a page.
#
# Serialiser path:
#   browser-serialiser himalayas.app/pub-search-jobs '{"keywords":"head of ai","since":"2026-11-30","maxPages":5}'
#
# Direct path (offline parser test against a saved search reply):
#   tclsh9.0 pub-search-jobs.tcl <search.json>

source [file join [file dirname [info script]] lib himalayas.tcl]

# Caller keys -> the API's query parameter. Values pass through as given: the
# site names a value it does not take in a 400, which becomes the fault.
set ::SEARCH_PARAMS {
    keywords          q
    sort              sort
    country           country
    worldwide         worldwide
    exclude_worldwide exclude_worldwide
    seniority         seniority
    employment_type   employment_type
    company           company
    timezone          timezone
    ai_training       ai_training
}
# Keys whose value may be a list; the API takes them comma-separated.
set ::SEARCH_LISTS {seniority employment_type company}
set ::SEARCH_BOOLS {worldwide exclude_worldwide}

# The caller's argument is a JSON object, and `maxPages` is required: the skill
# keeps no page count of its own (INVARIANTS.md).
proc search_args {raw} {
    set raw [string trim $raw]
    if {[string index $raw 0] ne "\{"} {
        error "pass a JSON object naming the search and maxPages, the number of pages to read"
    }
    set a [dict create since "" start 1 maxPages ""]
    foreach k [dict keys $::SEARCH_PARAMS] { dict set a $k "" }
    if {[catch {::json::json2dict $raw} in]} { error "arguments are not JSON: $in" }
    dict for {k v} $in {
        if {![dict exists $a $k]} {
            error "'$k' is not a job-search key ([join [dict keys $a] {, }])"
        }
        if {$v eq "null"} continue
        # json2dict reads ["Full Time"] and "Full Time" alike as text, so a
        # list key given as a string is kept whole as one value.
        if {$k in $::SEARCH_LISTS && ![regexp "\"$k\"\\s*:\\s*\\\[" $raw]} {
            set v [list $v]
        }
        dict set a $k $v
    }
    return [search_check $a]
}

proc search_check {a} {
    foreach k $::SEARCH_BOOLS {
        set v [dict get $a $k]
        if {$v ne "" && $v ni {true false}} { error "$k takes true or false" }
    }
    set since [dict get $a since]
    if {$since ne ""} {
        if {![regexp {^\d{4}-\d{2}-\d{2}$} $since]} { error "since takes a date as YYYY-MM-DD" }
        set sort [dict get $a sort]
        if {$sort ne "" && $sort ne "recent"} {
            error "since reads the list newest first (sort recent); it cannot be combined with sort '$sort'"
        }
        dict set a sort recent
    }
    if {[dict get $a maxPages] eq ""} {
        error "maxPages is required: say how many pages to read (Himalayas serves 20 jobs a page)"
    }
    foreach k {start maxPages} {
        set v [dict get $a $k]
        if {![string is integer -strict $v] || $v < 1} { error "$k must be a positive integer" }
    }
    set any 0
    foreach k [dict keys $::SEARCH_PARAMS] {
        if {$k ne "sort" && [dict get $a $k] ne ""} { set any 1 }
    }
    if {!$any} { error "no search given: keywords and every filter are empty" }
    return $a
}

proc search_url {a page} {
    set pairs {}
    dict for {k p} $::SEARCH_PARAMS {
        set v [dict get $a $k]
        if {$v eq ""} continue
        if {$k in $::SEARCH_LISTS} { set v [join $v ,] }
        lappend pairs "$p=[hl_qcomp $v]"
    }
    lappend pairs "page=$page"
    return "$::HL_BASE/jobs/api/search?[join $pairs &]"
}

# A search reply's jobs, after checking it is one.
proc search_jobs {data} {
    foreach k {jobs totalCount} {
        if {![dict exists $data $k]} { error "the search reply has no '$k'" }
    }
    return [dict get $data jobs]
}

# Page from `start` until the list ends, `since` is passed, or maxPages is spent.
proc run_search {a} {
    set since [dict get $a since]
    set seen [dict create]
    set rows {}
    set page [dict get $a start]
    set pages 0
    set dropped 0
    set total ""
    set more 0
    set stopped ""
    while {1} {
        if {$pages >= [dict get $a maxPages]} { set more 1; set stopped maxPages; break }
        set url [search_url $a $page]
        if {[catch {hl_fetch $url} r]} {
            if {$pages == 0} { error $r }
            set more 1; set stopped $r; break
        }
        set status [dict get $r status]
        set data [dict get $r data]
        if {$status != 200} {
            set why "HTTP $status: [hl_get $data errors]"
            if {$pages == 0} { error "the site refused the search ($why)" }
            set more 1; set stopped $why; break
        }
        set jobs [search_jobs $data]
        set total [dict get $data totalCount]
        incr pages
        set fresh 0
        foreach j $jobs {
            set id [hl_get $j guid]
            if {[dict exists $seen $id]} continue
            dict set seen $id 1
            if {$since ne "" && [string compare [hl_date [hl_get $j pubDate]] $since] < 0} {
                incr dropped; continue
            }
            lappend rows [hl_job_json $j]
            incr fresh
        }
        log "page=$page jobs=[llength $jobs] kept=$fresh total=$total"
        # The reply's own offset, limit and total mark the last page, so the
        # page past the end is never asked for.
        set offset [hl_get $data offset]
        set limit  [hl_get $data limit]
        if {![llength $jobs] || ([string is integer -strict $offset] && [string is integer -strict $limit]
                && $offset + $limit >= $total)} {
            set stopped end; break
        }
        # Under sort recent a page whose last row is older than `since` ends the
        # read, though the order is only roughly by date (SKILL.md, Search jobs).
        # Page 1 opens with rows out of order, so the last row decides.
        if {$since ne "" && [string compare [hl_date [hl_get [lindex $jobs end] pubDate]] $since] < 0} {
            set stopped since; break
        }
        incr page
    }
    set q {}
    dict for {k p} $::SEARCH_PARAMS {
        set v [dict get $a $k]
        if {$v eq ""} continue
        if {$k in $::SEARCH_LISTS} {
            lappend q $k [hl_strarr $v]
        } elseif {$k in $::SEARCH_BOOLS} {
            lappend q $k $v
        } else {
            lappend q $k [hl_str $v]
        }
    }
    if {$since ne ""} { lappend q since [hl_str $since] }
    set result [json::write object \
        query   [json::write object {*}$q] \
        pages   $pages \
        total   [expr {[string is integer -strict $total] ? $total : "null"}] \
        count   [llength $rows] \
        dropped_before_since $dropped \
        stopped_by [hl_str $stopped] \
        results [json::write array {*}$rows]]
    # `page` is the first page not read: the next after maxPages, or the one
    # that failed.
    set cursor [expr {$more ? $page : ""}]
    return [dict create result $result cursor $cursor hasMore $more]
}

proc serialiser_run {skillArgs} {
    if {[catch {run_search [search_args [lindex $skillArgs 0]]} r]} {
        emit [envelope_fault $r]
        return
    }
    emit [envelope_ok $r]
}

# Skipped when sourced as a serialiser skill.
if {[info exists argv0] && [file tail [info script]] eq [file tail $argv0]} {
    if {[llength $argv] != 1} {
        puts stderr "Usage: pub-search-jobs.tcl <search.json>"
        exit 1
    }
    fconfigure stdout -encoding utf-8
    set f [open [lindex $argv 0] r]; fconfigure $f -encoding utf-8
    set body [read $f]; close $f
    foreach j [search_jobs [::json::json2dict $body]] { puts [hl_job_json $j] }
}
