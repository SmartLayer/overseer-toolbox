---
name: icp.administracionelectronica.gob.es
description: "Spain's Cita Previa Extranjería: is a police appointment (TIE fingerprints, other foreigner procedures) on offer right now in a province, at any office."
allowed-tools: Bash
argument-hint: <province> <procedure> <nie> <full name> <nationality>
---

# Cita Previa Extranjería

The booking site of the Policía Nacional and the Oficinas de Extranjería. Appointments are released sporadically, and most of the time every office in a province answers that none are available, so the question this answers is whether any is on offer at this moment. Public, no login; the site asks for the applicant's identity before it answers.

## Prerequisites

The applicant the site asks about, in `$HOME/.config/magazines/config.ini`:

```ini
[icp.administracionelectronica.gob.es]
nie = Y0000000X
name = JOHN DOE
nationality = AUSTRALIA
```

`name` is the full name as the NIE record carries it; `nationality` is a country as the form's list names it (`AUSTRALIA`, `CHINA`, `REINO UNIDO`) or its numeric code there. These are personal data: pass them by the shell substitution `COMMAND-SURFACE.md` describes, so they reach the process without passing through the conversation.

## Check

```bash
browser-serialiser icp.administracionelectronica.gob.es/pub-check-availability Cádiz 4010 \
    "$(ini icp.administracionelectronica.gob.es nie)" "$(ini icp.administracionelectronica.gob.es name)" "$(ini icp.administracionelectronica.gob.es nationality)"
```

`province` is the name the site lists (`Cádiz`, `Madrid`, `Illes Balears`), matched ignoring case and accents. `procedure` is the site's procedure code or a fragment of its name. The codes held in the provinces looked at on 2026-12-10, Madrid and Cádiz among them:

- `4010` POLICÍA-TOMA DE HUELLAS (EXPEDICIÓN DE TARJETA) INICIAL, RENOVACIÓN, DUPLICADO Y LEY 14/2013: fingerprints for the resident card, booked in the province of residence.
- `4036` POLICIA - RECOGIDA DE TARJETA DE IDENTIDAD DE EXTRANJERO (TIE).
- `4047` POLICÍA-EXPEDICIÓN DE TARJETAS CUYA AUTORIZACIÓN RESUELVE LA DIRECCIÓN GENERAL DE GESTIÓN MIGRATORIA: listed in Madrid, absent from Cádiz.

A fragment matching several procedures is a fault that lists them, which is also how to read a province's list.

`result.status` is:

- `none`: the site's "En este momento no hay citas disponibles".
- `offered`: the answer page carries a list or radio buttons, the shape of an office or slot choice.
- `other`: any other answer page.

`result.answer` holds the page's text (`text`), its lists (`lists`) and its radio labels (`radios`); `result.html` holds the page's markup whenever the status is not `none`. Only the `none` page has been observed (every check on 2026-12-10, evening in Spain), so `offered` is recognised by shape and its contents are not parsed into offices and times; the markup is kept so the first one seen can be read. `province` and `procedure` echo what the site matched.

The run stops at the page that answers. It never picks an office or a slot, and the harness refuses the site's confirm and save steps (`acVerificarCita`, `acGrabarCita`). A fault names the step it stopped at; a form that asks for more than NIE, name and nationality (some procedures add a year of birth) is a fault naming the extra fields.

## How the site works

The flow is server-rendered form posts: the province page `citar?p=<n>`, the procedure's information page `acInfo`, the applicant form `acEntrada`, the options page `acValidarEntrada` (which echoes the applicant's name and NIE), and "Solicitar Cita", whose answer is `acCitar`. Each page loads behind an F5 bot-defence script that clears itself in the browser within seconds; a capture taken at the first load event reads the challenge page ("Please enable JavaScript … support ID"), and waiting 4 seconds reaches the real page (2026-12-10). curl gets F5's "Request Rejected", and the server omits its intermediate certificate, so curl also fails verification.

The applicant form's fields differ by procedure: TIE collection has no nationality list, and NIE assignment asks for a year of birth.
