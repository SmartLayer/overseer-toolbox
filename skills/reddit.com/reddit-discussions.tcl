#!/usr/bin/env tclsh
# reddit-discussions.tcl - return full Reddit discussions (post body + comment
# tree) for a search or a subreddit listing, fetched in a single browser session
# over the policed serialiser surface.
#
# A Reddit search hit is always a post (submission); its comments/<id>.json
# endpoint returns the post and its comment tree together, so one fetch per hit
# yields the whole discussion. Reddit answers its listing .json endpoints
# (search, a subreddit's hot/new/top) with a 403 block page, so the posts are
# read off Reddit's own search or subreddit page, scrolled until it holds
# enough; each post's discussion is then fetched as .json through the `api` verb
# on the signed-in www.reddit.com origin, and the rendered discussions emitted.
#
# Invoked by reference through browser-serialiser:
#   browser-serialiser reddit.com/reddit-discussions \
#       --query "SEARCH TERMS" [--subreddit SUB] \
#       [--sort relevance|new|top|comments] [--time all|year|month|week|day] \
#       [--limit 5] [--comments 15] [--more 3] [--page 100]
#   browser-serialiser reddit.com/reddit-discussions \
#       --subreddit SUB [--sort hot|new|top] [--limit 5] [--comments 15] [--more 3] [--page 100]
#   browser-serialiser reddit.com/reddit-discussions \
#       --url POST_URL [--comments 15] [--more 3] [--page 100]
#
# --more caps the extra reads spent per discussion on "load more comments" stubs
# (0 leaves the first .json page unexpanded). --page is the comment count asked
# of each .json read, the first included, decoupled from --comments, which caps
# how many are finally emitted.

source [file dirname [info script]]/reddit.tcl

# Percent-encode a query string for a URL (RFC 3986 unreserved kept literal).
proc quote_plus {s} {
    set out ""
    foreach ch [split $s ""] {
        if {[string match {[A-Za-z0-9._~-]} $ch]} {
            append out $ch
        } elseif {$ch eq " "} {
            append out "+"
        } else {
            foreach byte [split [encoding convertto utf-8 $ch] ""] {
                append out [format %%%02X [scan $byte %c]]
            }
        }
    }
    return $out
}

# The page that lists the posts: Reddit's search results, within a subreddit
# when one is given, or the subreddit's own listing when there is no query.
proc listing_page_url {query subreddit sort time} {
    set base "https://www.reddit.com"
    if {$subreddit ne ""} { append base "/r/$subreddit" }
    if {$query ne ""} {
        return "$base/search/?q=[quote_plus $query]&type=posts&sort=$sort&t=$time"
    }
    if {$sort ni {hot new top rising}} {
        set sort "hot"
    }
    return "$base/$sort/?t=$time"
}

# The posts the listing page shows, in page order, one permalink each
# (/r/SUB/comments/ID/slug/). A subreddit page carries them as <shreddit-post
# permalink>, a search page as links inside its post results.
set ::listing_js {(() => {
    const seen = new Set(), out = [];
    const els = document.querySelectorAll('shreddit-post[permalink], search-telemetry-tracker[data-testid="search-sdui-post"] a[href*="/comments/"]');
    for (const el of els) {
        const m = (el.getAttribute('permalink') || el.getAttribute('href') || '').match(/\/r\/[^\/]+\/comments\/([a-z0-9]+)(\/[^\/?#]*)?/i);
        if (m && !seen.has(m[1])) { seen.add(m[1]); out.push(m[0].replace(/\/?$/, '/')); }
    }
    return out.join('\n');
})()}

# Read the listing page's permalinks, scrolling for more until it holds $limit
# or a scroll brings nothing new. A scroll that does not end the loop adds at
# least one post, so $limit scrolls always suffice.
proc listing_permalinks {limit} {
    set links [lsearch -all -inline -not -exact [split [eval $::listing_js] \n] ""]
    set scrolls 0
    while {[llength $links] < $limit && $scrolls < $limit} {
        eval {window.scrollTo(0, document.body.scrollHeight)}
        dwell 3
        set more [lsearch -all -inline -not -exact [split [eval $::listing_js] \n] ""]
        if {[llength $more] <= [llength $links]} { break }
        set links $more
        incr scrolls
    }
    return [lrange $links 0 [expr {$limit-1}]]
}

# The harness entry proc: parses the arguments, reads the listing page (or takes
# --url), fetches each discussion with `api`, and renders with the shared
# printers captured into the emitted string.
proc serialiser_run {skillArgs} {
    set query ""
    set subreddit ""
    set sort "relevance"
    set time "all"
    set limit 5
    set comments 15
    set more 3
    set page 100
    set url ""
    for {set i 0} {$i < [llength $skillArgs]} {incr i} {
        set arg [lindex $skillArgs $i]
        switch -- $arg {
            --query     { incr i; set query [lindex $skillArgs $i] }
            --subreddit { incr i; set subreddit [lindex $skillArgs $i] }
            --sort      { incr i; set sort [lindex $skillArgs $i] }
            --time      { incr i; set time [lindex $skillArgs $i] }
            --limit     { incr i; set limit [lindex $skillArgs $i] }
            --comments  { incr i; set comments [lindex $skillArgs $i] }
            --more      { incr i; set more [lindex $skillArgs $i] }
            --page      { incr i; set page [lindex $skillArgs $i] }
            --url       { incr i; set url [lindex $skillArgs $i] }
            default {
                emit "reddit-discussions.tcl: unknown argument: $arg"
                return
            }
        }
    }
    if {$query eq "" && $subreddit eq "" && $url eq ""} {
        emit "give --url, --query, and/or --subreddit"
        return
    }

    # The page navigated to is also the origin the `api` replay runs from, so
    # every .json read carries the signed-in session's cookies.
    set posts {}
    if {$url ne ""} {
        # Direct read of one known thread: no listing, just the permalink the
        # discussion loop reads. Accept a full URL on any reddit host or a bare
        # path, with or without a trailing .json.
        nav "https://www.reddit.com/" --wait 3
        if {[dict get [state] terminal] ne ""} {
            emit "reddit: not reachable ([dict get [state] terminal])"
            return
        }
        regexp {^[a-z]+://[^/]+(/.*)$} $url -> path
        if {![info exists path]} { set path $url }
        set path [regsub {\.json.*$} $path ""]
        lappend posts [dict create permalink "[string trimright $path /]/"]
    } else {
        set page_url [listing_page_url $query $subreddit $sort $time]
        nav $page_url --wait 4
        if {[dict get [state] terminal] ne ""} {
            emit "reddit: not reachable ([dict get [state] terminal])"
            return
        }
        foreach permalink [listing_permalinks $limit] {
            lappend posts [dict create permalink $permalink]
        }
        if {[llength $posts] == 0} {
            # Name what the page was, so an empty search is told apart from a
            # page that is not a listing at all.
            emit "No posts on $page_url (page title: [eval {document.title}])"
            return
        }
    }

    reddit::sv_capture rendered {
        set head "# [llength $posts] discussion(s) for "
        if {$query ne ""} { append head "q='$query'" }
        if {$subreddit ne ""} { append head " in r/$subreddit" }
        puts "$head\n"
        set total [llength $posts]
        set i 0
        foreach p $posts {
            incr i
            set permalink [reddit::get $p permalink]
            set url "https://www.reddit.com$permalink.json?limit=$page&sort=top"
            set res [reddit::sv_fetch_json $url]
            puts "\n===== DISCUSSION $i/$total ====="
            if {[lindex $res 0] eq "error"} {
                puts "(comments fetch failed for $permalink: [lindex $res 1])"
                if {[dict get [state] terminal] ne ""} { break }  ;# the site refused: stop asking
                continue
            }
            reddit::cmd_thread [lindex $res 1] $comments reddit::sv_fetch_json $more {dwell 1} $page
            dwell 1  ;# pace requests
        }
    }
    emit $rendered
}
