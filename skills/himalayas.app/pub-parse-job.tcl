#!/usr/bin/env tclsh
# One Himalayas posting, read signed out from the site's documented single-job
# lookup: the posting address with /jobs/api after the domain. It answers 200
# with the record while the job is open, 410 once it has closed, and 404 for a
# job it never listed.
#
# Serialiser path:
#   browser-serialiser himalayas.app/pub-parse-job https://himalayas.app/companies/<company>/jobs/<slug>
#   browser-serialiser himalayas.app/pub-parse-job <company>/<slug>
#
# Direct path (offline parser test against a saved lookup reply):
#   tclsh9.0 pub-parse-job.tcl <job.json> [status] [posting-url]

source [file join [file dirname [info script]] lib himalayas.tcl]

# The company and job slugs from a posting address (with or without /jobs/api,
# query or trailing slash) or from "<company>/<slug>".
proc parse_target {arg} {
    set arg [string trim $arg]
    set s [hl_slugs $arg]
    if {[llength $s]} { return $s }
    if {[regexp {^([A-Za-z0-9][A-Za-z0-9._~-]*)/([A-Za-z0-9][A-Za-z0-9._~-]*)/?$} $arg -> c j]} {
        return [list $c $j]
    }
    return {}
}

# A lookup reply and its status -> the result object, or an error.
proc parse_reply {status data company slug} {
    set guid "$::HL_BASE/companies/$company/jobs/$slug"
    switch -- $status {
        200 {
            if {![dict exists $data job]} { error "the lookup reply has no 'job'" }
            return [hl_job_json [dict get $data job] [list closed false]]
        }
        410 {
            # A closed job's reply carries only when it closed.
            return [json::write object \
                job_id       [hl_str $guid] \
                url          [hl_str $guid] \
                company_slug [hl_str $company] \
                closed       true \
                expiry_date  [hl_strornull [hl_date [hl_get $data expiryDate]]]]
        }
        404 {
            error "removed: Himalayas lists no job at $guid ([hl_get $data errors])"
        }
        default {
            error "the job lookup answered HTTP $status: [hl_get $data errors]"
        }
    }
}

proc serialiser_run {skillArgs} {
    set arg [lindex $skillArgs 0]
    set target [parse_target $arg]
    if {![llength $target]} {
        emit [envelope_fault "Usage: himalayas.app/pub-parse-job https://himalayas.app/companies/<company>/jobs/<slug> (got '$arg')"]
        return
    }
    lassign $target company slug
    set url "$::HL_BASE/jobs/api/companies/[hl_qcomp $company]/jobs/[hl_qcomp $slug]"
    if {[catch {
        set r [hl_fetch $url]
        parse_reply [dict get $r status] [dict get $r data] $company $slug
    } result]} {
        emit [envelope_fault $result]
        return
    }
    emit [envelope_ok [dict create result $result]]
}

# Skipped when sourced as a serialiser skill.
if {[info exists argv0] && [file tail [info script]] eq [file tail $argv0]} {
    if {[llength $argv] < 1} {
        puts stderr "Usage: pub-parse-job.tcl <job.json> \[status\] \[posting-url\]"
        exit 1
    }
    fconfigure stdout -encoding utf-8
    set f [open [lindex $argv 0] r]; fconfigure $f -encoding utf-8
    set body [read $f]; close $f
    set status [expr {[llength $argv] > 1 ? [lindex $argv 1] : 200}]
    set data [::json::json2dict $body]
    set guid [lindex $argv 2]
    if {[dict exists $data job guid]} { set guid [dict get $data job guid] }
    lassign [hl_slugs $guid] company slug
    if {[catch {parse_reply $status $data $company $slug} r]} {
        puts [envelope_fault $r]
    } else {
        puts [envelope_ok [dict create result $r]]
    }
}
