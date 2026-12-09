#!/usr/bin/env tclsh
# serialiser: secret-args
# Ask Cita Previa Extranjería whether a procedure has an appointment on offer
# in a province, at any office, for one applicant. Read-only: it stops at the
# first page after "Solicitar Cita" and never picks a slot.
#
# Usage:
#     browser-serialiser icp.administracionelectronica.gob.es/pub-check-availability \
#         <province> <procedure> <nie> <full name> <nationality>
#
# The applicant fields are personal data, so the line above keeps them out of
# the diagnostics log. The flow and the pages it classifies are in SKILL.md.

namespace eval icp {
    variable Base "https://icp.administracionelectronica.gob.es"
}

# A Tcl string as a JS string literal (JSON's string syntax is JS's).
proc icp::js {s} { return [json::write string $s] }

# Evaluate JS in the page, naming the step and the page in any fault, so a
# renamed control reports which step lost it.
proc icp::step {label jsExpr} {
    if {[catch {eval $jsExpr} res]} {
        set at ""
        catch {set at [eval {location.pathname}]}
        error "$label at $at: $res"
    }
    return $res
}

proc icp::here {} { return [icp::step location {location.pathname}] }

# The site reports a field it rejects with alert(); a dialog left open stalls
# the page, so alerts are kept in a list the skill reads instead.
proc icp::trap_alerts {} {
    icp::step alerts {(function(){window.__icpAlerts=[];window.alert=function(m){window.__icpAlerts.push(String(m))};return 1})()}
}
proc icp::alerts {} {
    return [icp::step alerts {JSON.stringify(window.__icpAlerts||[])}]
}

# Choose the option of <select id=$id> whose value equals $want, or whose text
# matches it ignoring case and accents. Returns the chosen value, "" for none,
# or "ambiguous|<texts>" when a text fragment matches more than one option.
proc icp::choose {id want {exactText 0}} {
    set js [string map [list @ID@ [icp::js $id] @W@ [icp::js $want] @EX@ $exactText] {(function(){
        var s=document.getElementById(@ID@); if(!s) return "missing";
        var norm=function(t){return t.normalize("NFD").replace(/[̀-ͯ]/g,"").toLowerCase().trim()};
        var w=norm(@W@), opts=[].slice.call(s.options).filter(function(o){return o.value!=="" && o.value!=="-1" && o.value!=="0"});
        var hit=opts.filter(function(o){return o.value===@W@});
        if(!hit.length) hit=opts.filter(function(o){return norm(o.text)===w});
        if(!hit.length && !@EX@) hit=opts.filter(function(o){return norm(o.text).indexOf(w)>=0});
        if(hit.length>1) return "ambiguous|"+hit.map(function(o){return o.text.trim()}).join("; ");
        if(!hit.length) return "";
        s.value=hit[0].value; s.dispatchEvent(new Event("change",{bubbles:true}));
        return hit[0].value;
    })()}]
    return [icp::step "select $id" $js]
}

proc serialiser_run {skillArgs} {
    lassign $skillArgs province procedure nie name nationality
    if {[llength $skillArgs] != 5 || "" in [list $province $procedure $nie $name $nationality]} {
        emit [envelope_fault "usage: icp.administracionelectronica.gob.es/pub-check-availability <province> <procedure> <nie> <full name> <nationality>"]
        return
    }
    if {[catch {icp::run $province $procedure $nie $name $nationality} res]} {
        emit [envelope_fault $res]
        return
    }
    emit [envelope_ok [dict create result $res]]
}

proc icp::run {province procedure nie name nationality} {
    variable Base
    veto "*acGrabarCita*"
    veto "*acVerificarCita*"

    # The entry page sits behind an F5 check that clears itself within a few
    # seconds of loading (4 s was enough, 2026-12-10).
    nav "$Base/icpplus/index.html" --wait 4
    if {[dict get [state] terminal] ne ""} { error "wall: [dict get [state] terminal]" }
    set prov [icp::choose form $province 1]
    if {$prov eq "missing"} { error "the province selector is gone (select#form); the page may still be the F5 check" }
    if {$prov eq ""} { error "no province matches '$province'" }
    if {[string match ambiguous|* $prov]} { error "'$province' matches several provinces: [string range $prov 10 end]" }
    set provName [icp::step province-name {(function(){var s=document.getElementById("form");return s.options[s.selectedIndex].text.trim()})()}]
    dwell 1
    click "#btnAceptar"
    dwell 4

    # Any office: the selector's "Cualquier oficina".
    icp::step office {(function(){var s=document.getElementById("sede");if(s)s.value="99";return 1})()}
    set procJs [string map [list @W@ [icp::js $procedure]] {(function(){
        var norm=function(t){return t.normalize("NFD").replace(/[̀-ͯ]/g,"").toLowerCase().trim()};
        var w=norm(@W@), hits=[];
        [].slice.call(document.querySelectorAll("select[id^='tramiteGrupo']")).forEach(function(s){
            [].slice.call(s.options).forEach(function(o){
                if(o.value==="-1") return;
                if(o.value===@W@ || norm(o.text).indexOf(w)>=0) hits.push([s,o]);
            });
        });
        var exact=hits.filter(function(h){return h[1].value===@W@});
        if(exact.length) hits=exact;
        if(!hits.length) return "";
        if(hits.length>1) return "ambiguous|"+hits.map(function(h){return h[1].value+" "+h[1].text.trim()}).join("; ");
        hits[0][0].value=hits[0][1].value; hits[0][0].dispatchEvent(new Event("change",{bubbles:true}));
        return hits[0][1].value+"|"+hits[0][1].text.trim();
    })()}]
    set proc [icp::step procedure $procJs]
    if {$proc eq ""} { error "no procedure in $provName matches '$procedure'" }
    if {[string match ambiguous|* $proc]} { error "'$procedure' matches several procedures in $provName: [string range $proc 10 end]" }
    lassign [split $proc |] procCode procName
    dwell 1
    icp::trap_alerts
    click "#btnAceptar"
    dwell 4
    if {![string match *acInfo* [icp::here]]} { error "after choosing the procedure the site showed [icp::here], not its information page" }
    click "#btnEntrar"
    dwell 4
    if {![string match *acEntrada* [icp::here]]} { error "Entrar led to [icp::here], not the applicant form" }

    # The form's fields differ by procedure: some add a year of birth or
    # other documents. Fill the three this skill takes, and stop on any other
    # required field rather than submit a form the site will refuse.
    set extra [icp::step form-fields {(function(){
        var known={txtIdCitado:1,txtDesCitado:1,txtPaisNac:1};
        return [].slice.call(document.querySelectorAll("#citadoForm input[type=text],#citadoForm select"))
            .filter(function(e){return !known[e.id] && e.offsetParent!==null})
            .map(function(e){return e.id}).join(",");
    })()}]
    if {$extra ne ""} { error "the form for this procedure asks for fields this skill does not fill: $extra" }
    icp::step nie-field {(function(){var r=document.getElementById("rdbTipoDocNie");if(r)r.click();document.getElementById("txtIdCitado").focus();return 1})()}
    type $nie
    icp::step name-field {document.getElementById("txtDesCitado").focus()}
    type $name
    set hasCountry [icp::step country-field {document.getElementById("txtPaisNac")?1:0}]
    if {$hasCountry} {
        set c [icp::choose txtPaisNac $nationality 1]
        if {$c eq ""} { error "no nationality matches '$nationality'" }
        if {[string match ambiguous|* $c]} { error "'$nationality' matches several nationalities" }
    }
    dwell 1
    icp::trap_alerts
    click "#btnEnviar"
    dwell 4
    if {![string match *acValidarEntrada* [icp::here]]} {
        error "the site did not accept the applicant: [icp::alerts] [string range [icp::step text {document.body.innerText}] 0 300]"
    }

    # "Solicitar Cita". The page after it is the answer.
    icp::trap_alerts
    click "#btnEnviar"
    dwell 6
    set page [icp::here]
    set answer [icp::step answer {(function(){
        var main=document.querySelector("#mainWindow, .mf-main--content, main")||document.body;
        var t=main.innerText.replace(/\n{3,}/g,"\n\n").trim();
        var lists=[].slice.call(document.querySelectorAll("select")).map(function(s){
            return {id:s.id||s.name, options:[].slice.call(s.options).filter(function(o){return o.value!==""}).map(function(o){return o.text.trim()})};
        });
        var radios=[].slice.call(document.querySelectorAll("input[type=radio]")).map(function(r){
            var l=r.id?document.querySelector("label[for='"+r.id+"']"):null;
            return (l?l.innerText:(r.parentElement?r.parentElement.innerText:r.value)).trim();
        });
        return JSON.stringify({text:t.slice(0,3000),lists:lists,radios:radios});
    })()}]
    set none [string match "*no hay citas disponibles*" $answer]
    if {[string match *acValidarEntrada* $page]} {
        error "Solicitar Cita left the page where it was: [icp::alerts]"
    }
    # Only the "none" page has been seen (2026-12-10). A page carrying a
    # list or radio buttons is taken as the offer; any other page is "other",
    # reported with its text and markup for a person to read.
    if {$none} {
        set status none
    } elseif {[regexp {"options":\["|"radios":\["} $answer]} {
        set status offered
    } else {
        set status other
    }
    return [json::write object \
        status [json::write string $status] \
        province [json::write string $provName] \
        procedure [json::write object code [json::write string $procCode] name [json::write string $procName]] \
        page [json::write string $page] \
        answer $answer \
        html [expr {$none ? "null" : [json::write string [dump]]}]]
}
