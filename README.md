# Jelly für Apple TV

Nativer Jellyfin-Client für tvOS 18+, komplett in SwiftUI. Spielt die Originaldateien ab – Video wird nie vom Server neu kodiert.

## Starten

1. `Jelly.xcodeproj` in Xcode öffnen und Swift-Pakete auflösen lassen.
2. Scheme **Jelly**, Ziel Apple TV oder tvOS-Simulator.
3. Für ein echtes Gerät unter *Signing & Capabilities* das eigene Team und eine eindeutige Bundle-ID eintragen.

### Auf das Apple TV installieren – nur Terminal

Für einen Mac ohne Bildschirm: Das Skript baut, erstellt Bundle-ID und tvOS-Entwicklungsprofil über die App-Store-Connect-API, signiert mit [`rcodesign`](https://github.com/indygreg/apple-platform-rs) (kein Schlüsselbund nötig) und installiert per `devicectl` auf dem gekoppelten Apple TV.

```sh
ASC_KEY_ID=<Key-ID> ASC_ISSUER_ID=<Issuer-ID> SIGNING_CERT_DIR=<Ordner mit dev.key + dev.pem> Scripts/install-appletv.sh
```

Der API-Schlüssel braucht die Rolle Admin (App-IDs anlegen). Ohne `ASC_KEY_ID` signiert das Skript stattdessen mit der in Xcode angemeldeten Apple-ID.

Nach Änderungen an `project.yml`: `xcodegen generate`. App-Icon und Top-Shelf neu erzeugen: `xcrun swift Scripts/GenerateArtwork.swift`.

## Anmeldung

- **Server finden ohne Tippen:** UDP-Discovery (Port 7359) plus Scan des lokalen /24-Netzes auf Port 8096. Meldet ein Docker-Server eine interne Adresse, wird die echte IP genutzt. Zuletzt genutzte Server stehen oben.
- **Adresse eingeben** genügt als `192.168.1.20`, `jellyfin.example.com` oder kopierter Web-Link – Protokoll und Port werden automatisch durchprobiert.
- **Profile** mit Avataren, sofern der Server sie zeigt; Konten ohne Passwort melden sich mit einem Klick an.
- **Mit Code anmelden** (Quick Connect): Code in der Jellyfin-App auf dem Handy bestätigen.
- **Mehrere Server und Profile** auf einem Apple TV: Einstellungen › Server listet alle verbundenen Server (Adresse, Version, Anzahl Profile); ein Klick wechselt zum dort zuletzt genutzten Profil, „Server hinzufügen" verbindet einen weiteren. Darunter die Profile des aktiven Servers mit Hinzufügen und Abmelden. „Wer schaut gerade?" beim Start zeigt bei mehreren Servern den Server unter jedem Profil. Beim Wechsel werden alle Tabs frisch aufgebaut. Tokens liegen im Schlüsselbund.
- **Heimnetz automatisch:** Ist derselbe Server (gleiche Server-ID) im lokalen Netz erreichbar, spricht die App ihn direkt an statt über Internet/Proxy.

## Bibliothek

- Startseite mit Titel-Karussell, Weiterschauen, Nächste Folgen, Neu in …, Favoriten, Sammlungen, Playlists und Bibliotheken; „Weiterschauen" auch im Top Shelf.
- **Meine Liste:** Das Lesezeichen auf Detailseiten und der Eintrag „Merken“ in den Kartenmenüs merken Filme, Serien, Heimvideos und Titel aus „Erkunden“. Die Startseite zeigt die Reihe, die Seite dahinter ordnet nach Jetzt abspielbar, Teilweise verfügbar, Gewünscht und Vorgemerkt. Die Liste liegt pro Profil auf dem eigenen Jellyfin-Server. Merken schickt nie einen Wunsch an Jellyseerr. Schlüssel ist die TMDB-Nummer mit der Art (`movie-603`), deshalb wird aus einem Wunsch der Film, sobald er in der Bibliothek liegt (`Jelly/Core/Bookmark.swift`, `Jelly/Core/MyList.swift`). Solange eine Seite offen ist, wandert und verschwindet darauf keine Karte; neu geordnet wird beim nächsten Öffnen.
- **Weiterschauen aufräumen:** Kachel in „Weiterschauen“ oder „Nächste Folgen“ gedrückt halten (Mac: Rechtsklick), dann „Aus Weiterschauen entfernen“ oder „Serie pausieren“. Position und Gesehen-Status bleiben, wie sie sind. Wird der Titel wieder geschaut, egal auf welchem Gerät, kommt er von selbst zurück. Gilt auch für Top Shelf, Widget und Siri (`Jelly/Core/HiddenTitles.swift`); die Liste steht unter Einstellungen › Bibliothek › Ausgeblendete Titel. Ein Film merkt sich dabei auch seine TMDB-Nummer: Von mehreren Fassungen zeigt Jellyfin 12 in „Weiterschauen“ die zuletzt gespielte, unter einer eigenen ID.
- **Bewertungen** auf Detailseiten und im Karussell, einzeln abschaltbar (Einstellungen › Bewertungen): IMDb aus IMDbs öffentlichem Bewertungs-Datensatz (für private Nutzung frei, wöchentlich geladen, Zuordnung über die IMDb-ID des Servers) und Rotten Tomatoes aus den Kritikerwerten des Servers.
- **Bildschirmschoner „Cover-Wand"** wie bei iTunes: Nach einstellbarer Zeit ohne Eingabe im Menü füllen die Cover den Bildschirm und drehen sich nacheinander um. Jeder Tastendruck beendet ihn; nach einer Stunde übernimmt der Ruhezustand des Apple TV.

## Wiedergabe

Jede Datei läuft als Original: [AetherEngine](https://github.com/superuser404notfound/AetherEngine) öffnet sie auf dem Apple TV, verpackt H.264 und HEVC dort selbst für Apples Player um und decodiert alles andere mit eigenen Decodern. Der Server muss dafür nichts tun; Video wird nie neu kodiert.

| Datei | Weg | Ergebnis |
| --- | --- | --- |
| H.264/HEVC in MKV, MP4, TS … | AetherEngine verpackt auf dem Apple TV in fMP4 um, Apple-Player | Dolby Vision (Profil 5, 8; Profil 7 als 8.1), HDR10+, HDR10, HLG, Bildrate passend |
| E-AC-3 mit Atmos, AC-3, AAC, FLAC | Ton 1:1 kopiert | Dolby Atmos als Bitstream |
| TrueHD, DTS, DTS-HD MA, PCM … | verlustfrei als FLAC an Apples Player | Mehrkanal-PCM am Receiver (an Stereo-Ausgängen Dolby Digital+) |
| AV1 ohne AV1-Hardware, VP9, VC-1, MPEG-2, MPEG-4 … | Software-Decoder der Engine (dav1d, FFmpeg) | HDR10, HLG |

- Der Server packt nur noch, um Bandbreite zu sparen: „nur gewählte Tonspur“ (verlustfrei) oder eine Bitrate-Grenze bei zu langsamer Leitung. Taucht dabei ohne Grenze ein Grund auf, der das Video beträfe, spielt Jelly das Original. Scheitert Apples Player an einem Server-Stream, geht es mit dem Original weiter.
- Bild-Untertitel (PGS, VobSub, DVB) und Text-Untertitel zeigt Jelly auf jedem Weg; nur bei Server-Streams wechselt es für Bild-Untertitel an derselben Stelle zur Originaldatei.
- **ASS/SSA** rendert libass mit den in der MKV eingebetteten Schriften – Positionen, Effekte und Karaoke wie gestaltet.
- Bildwiederholrate und Dynamikbereich folgen dem Inhalt, wenn auf dem Apple TV *Einstellungen › Video und Audio › Inhalt anpassen* aktiv ist.
- Tonspur und Untertitel: was das Profil in der Serie zuletzt gewählt hat (Sprache und Art der Spur, nicht ihre Nummer), sonst Jellyfins Vorgabe für das Profil, sonst die Sprache des Apple TV. Die Wahl liegt auf dem eigenen Server und gilt auf Apple TV, iPhone, iPad und Mac, auch für Downloads (`Jelly/Core/TrackRules.swift`).
- **Untertitel suchen** (Panel „Untertitel“): fragt über Jellyfins `RemoteSearch` die Untertitel-Plugins des Servers, z. B. „Open Subtitles“ mit einem Konto von opensubtitles.com. Der Server legt die gewählte Datei neben den Film, Jelly zeigt sie ohne Unterbrechung. Sichtbar für Admins und Konten mit der Berechtigung zur Untertitelverwaltung.
- **„Was wurde gesagt?“** springt zum Anfang des Satzes vor etwa zehn Sekunden und zeigt Untertitel, bis die alte Stelle wieder erreicht ist (`Replay.swift`). Die gewählten Untertitel und die Wahl für die Serie bleiben, wie sie sind. Die Zeilen liest der zweite Untertitelkanal der Engine; sobald sie bekannt sind, zeichnet Jelly Kopien und gibt den Kanal zurück. In einer Gruppe springt nichts, dort steht „Zuletzt gesagt“ nur auf diesem Gerät, ohne dafür etwas vom Server zu laden.
- **Zweite Untertitel** stehen oben, nur als Text und nur zusammen mit ersten. Sie gehören zur Wahl für die Serie. `SubtitleLane.swift` sucht ihnen einen Platz, der frei von Schildern, Bild-Untertiteln, Leiste und Meldungen ist; er bleibt, solange die Zeile steht.
- Externe Untertitel zählt Jellyfin vor den Spuren der Datei; `MediaSource.fileIndex(of:)` rechnet auf die Nummer in der Datei zurück.
- Staffel lange drücken (Mac: Rechtsklick): ganze Staffel als gesehen oder ungesehen markieren. Ein Haken zeigt fertig gesehene Staffeln.
- **Geschwindigkeit:** 0,75× bis 2×, die Tonhöhe bleibt (`Jelly/Core/PlaybackSpeed.swift`). Gilt auch für die nächsten Folgen, bis der Player schließt; „Für diese Serie merken“ legt sie zur Regel der Serie. Auf iPhone und iPad läuft das Bild doppelt so schnell, solange ein Finger darauf liegt, auf dem Mac gibt es die Tasten + und −. Beim gemeinsamen Schauen läuft alles normal. Kommt das Bild nicht nach, kehrt Jelly zuerst zur normalen Geschwindigkeit zurück und lässt die Qualität, wie sie ist. Die Fernbedienung auf dem iPhone misst die Geschwindigkeit des anderen Geräts zwischen dessen Meldungen, weil Jellyfin sie nicht weitergibt.
- Pausiert spulen und dann klicken springt und spielt weiter.
- **Extras** auf den Seiten von Filmen und Serien: Trailer, entfernte Szenen und Making-of vom eigenen Server (`Extras.swift`). Sie laufen für sich und lassen den Stand des Films unberührt.
- **Intro überspringen:** Liefert der Server Media Segments (Jellyfin 10.10+ mit Intro-Skipper-Plugin), nutzt Jelly diese. Sonst erkennt Jelly Intros selbst: Der Server wandelt nur den Ton des ersten Viertels einer Folge (höchstens 10 min) in ein kleines Mono-MP3 um, Jelly bildet daraus Audio-Fingerabdrücke (Haitsma & Kalker, alle 23 ms) und sucht die längste Strecke, die eine Nachbarfolge derselben Staffel ebenfalls enthält (15 s bis 3 min). Ergebnis und Fingerabdrücke werden gespeichert; beim Abspielen wird die nächste Folge vorbereitet, auf der Detailseite die Folge hinter dem Abspielknopf. Kapitel namens „Intro" dienen bis dahin als Notlösung (nur im ersten Drittel). Einstellbar: Intros automatisch überspringen.
- **Abspann:** über Media Segments, Kapitel namens „Credits" oder per Ton-Vergleich der letzten Minuten zweier Folgen. Letzteres greift nur bei Serien, deren Abspann in jeder Folge gleich klingt, und nur, wenn er bis ans Ende reicht – eine Szene nach dem Abspann wird nie abgeschnitten. Sonst erscheint „Nächste Folge" am Ende. Nächste Folge startet nach 10 s Countdown.
- **Nächste Folge vorbereitet:** Kurz vor dem Abspann holt Jelly Details und Stream-Infos der nächsten Folge (und misst bei großen Dateien die Leitung, solange genug Puffer da ist), damit sie sofort startet. Das Ergebnis gilt nur für dasselbe Profil und höchstens zehn Minuten.
- **Unterbrechungen:** TV-Taste oder Ruhezustand pausieren und beenden die Sitzung auf dem Server an der genauen Position; erst Weiterspielen beginnt eine neue. Steht ein Film pausiert und jemand schaut ihn woanders weiter, schweigt dieser Player, damit die neuere Stelle bleibt; zurück in Jelly steht der Film pausiert an derselben Sekunde. Bricht die Verbindung mitten im Film ab oder hängt der Puffer länger als 20 s, verbindet Jelly bis zu dreimal mit wachsenden Pausen neu und spielt an derselben Sekunde weiter; erst dann kommt eine Fehlermeldung. Pufferpausen direkt nach einem Sprung zählen nicht als Hänger.
- **Leitung bricht mitten im Film ein:** Nach zwei Hängern innerhalb von fünf Minuten wählt Jelly selbst eine passende Qualität – anhand der Rate, mit der die Engine beim Nachladen tatsächlich Daten vom Server bekommt – und spielt an derselben Sekunde weiter. Nur bei „anpassen", nie nach einer eigenen Wahl im Qualität-Reiter.
- **Leitung wieder schnell:** Hat Jelly die Qualität selbst gesenkt (beim Start oder mitten im Film) und trägt die Leitung danach fünf Minuten lang ohne Hänger deutlich mehr (langsamste Sekunde zählt, mindestens das 1,5-Fache), schaltet Jelly wieder hoch – aber nur an einer ruhigen Stelle: beim nächsten Sprung (Spulen, ±10 s, Intro überspringen, Kapitel), wenn der Film mindestens 3 s pausiert (er bleibt dabei pausiert) oder zu Beginn des nächsten Kapitels; nicht in den letzten zehn Minuten. Muss Jelly danach wieder herunterschalten, wartet es beim nächsten Mal doppelt so lange. Die beim Film beobachtete Leitung gilt auch für den Start des nächsten Films.
- **Startbildschirm sofort:** Die zuletzt geladenen Reihen erscheinen beim Start direkt von der Festplatte (pro Profil) und werden im Hintergrund aufgefrischt.
- **Langsame Leitung:** Vor großen Dateien (über 15 Mbit/s) von einem Server außerhalb des Heimnetzes misst die App 4 s lang den echten Durchsatz (30 min gemerkt). Reicht er nicht, lässt sie zuerst ungenutzte Tonspuren weg (verlustfrei) und lässt erst dann den Server auf etwa 70 % der Leitung herunterrechnen. Jellyfins eigene „im Netzwerk"-Angabe ist hinter Reverse-Proxys unzuverlässig und wird nicht benutzt. Einstellbar unter Einstellungen › Langsame Verbindung, im Player unter ↓ › Qualität.
- **Verbindungsanalyse** (Einstellungen › Verbindung): prüft Erreichbarkeit und Antwortzeit des Servers, HTTPS und Proxy (z. B. Cloudflare), ob der Weg übers Heimnetz oder Internet führt und ob das Apple TV per LAN oder WLAN hängt, misst 8 s lang den Durchsatz an der größten Datei, rechnet aus, welcher Anteil der Bibliothek im Original läuft, testet bei Bedarf, wie schnell der Server umrechnet (und ob HDR erhalten bleibt), und zeigt, was Apple TV und Fernseher können. Jede Messung (auch die automatischen vor großen Filmen) wird gespeichert, daraus entsteht eine Übersicht nach Tageszeit. Am Ende stehen konkrete Tipps.
- Fortschritt, Pause, Tonspur, Untertitel und Wiedergabeart gehen an Jellyfin; „Weiterschauen" und „Nächste Folgen" erscheinen auch im Top Shelf des Apple-TV-Home-Bildschirms.

## Downloads (iPhone und iPad)

- **Herunterladen** auf der Detailseite (Pfeil neben Gesehen/Favorit), im Kontextmenü einer Folge oder für eine ganze Staffel auf der Serienseite. Das Fenster bietet **Original** (die Datei selbst), **Besser** (bis 1080p, höchstens 8 Mbit/s, Ton in 5.1 – Dolby Digital wird unverändert übernommen) und **Gut** (bis 720p, 3 Mbit/s, Stereo), jeweils mit Größe, freiem Speicher und einer Empfehlung fürs Gerät. Eine kleinere Stufe erscheint nur, wenn sie höchstens halb so groß ist wie die nächstbessere – sonst lohnt sie nicht. Empfohlen ist „Besser“, solange es passt (1 GB bleibt immer frei), sonst die nächstkleinere Stufe.
- Original kommt über `Items/{id}/Download` und respektiert damit die Jellyfin-Berechtigung „Downloads erlauben“; „Besser“ und „Gut“ rechnet der Server beim Senden um (`Videos/{id}/stream.mp4`, H.264 oder HEVC – je nachdem, was er kodieren darf). Umgerechnete Kopien sind SDR.
- Ein Hintergrund-`URLSession` lädt weiter, wenn Jelly geschlossen ist. Gespeichert wird in Application Support/Downloads (nicht in iCloud gesichert): Datei, Item- und Stream-Infos, Bild, Text-Untertitel als Dateien (beim Original nur externe und ASS samt Schriften) sowie Intro und Abspann.
- **Offline** spielt der Player die Datei ohne Server: Untertitel, „Intro überspringen“ und „Nächste Folge“ (die nächste geladene Folge) funktionieren. Die Position merkt sich Jelly. Beim nächsten Kontakt vergleicht es mit dem Server: Es zählt, was später geschaut wurde, nicht die weitere Stelle (`OfflineViewings.swift`). Ist der Server beim Start nicht erreichbar, führt „Downloads ansehen“ direkt zu den Downloads. Auch online spielt Jelly einen vorhandenen Download statt des Streams.
- Auf dem iPhone öffnet ein Knopf auf der Startseite die Downloads (ein sechster Tab würde hinter „Mehr“ verschwinden), auf dem iPad sind sie ein Tab; außerdem unter Einstellungen › Downloads.
- Debug-Startparameter: `JELLY_DOWNLOAD` (Item-IDs, kommagetrennt; öffnet die Auswahl), `JELLY_DOWNLOAD_QUALITY` (`original|better|good`, startet sofort), `JELLY_PLAY_OFFLINE` (Item-ID), `JELLY_CLOSE_AFTER` (Sekunden).

## Erkunden (Jellyseerr)

Tab „Erkunden": Filme und Serien, die noch nicht auf dem Server sind – „Gerade angesagt", beliebte und bald erscheinende Filme und Serien, „Deine Wünsche" und ganz oben eine Suchleiste für alle Filme und Serien, auch die noch nicht auf dem Server sind (der Fokus startet dort). Karten zeigen den Stand in Jellyseerr (in der Bibliothek, gewünscht, wird geladen, teilweise da) und bei laufenden Downloads einen Balken mit Prozent und Restzeit. Die Reihe „Wird geladen“ sammelt freigegebene Wünsche, die noch unterwegs sind (bei Admins des ganzen Haushalts, sonst die eigenen): laufend, in der Warteschlange, pausiert, beim Importieren oder noch ohne gefundenen Download. Die Detailseite zeigt Fortschritt, Restzeit und ungefähre Uhrzeit, bei Serien auch die einzelnen Folgen. Solange etwas lädt, fragt Jelly alle 30 Sekunden nach – Jellyseerr holt den Stand jede Minute bei Radarr und Sonarr. Die Detailseite wünscht Filme mit einem Klick, bei Serien wählt man die fehlenden Staffeln; was schon da ist, öffnet „Ansehen" direkt in der Bibliothek.

- **Automatisch verbunden:** Meldet man sich in Jelly mit Benutzername und Passwort (oder per Klick auf ein Profil ohne Passwort) bei Jellyfin an, meldet Jelly dasselbe Konto gleich auch beim Jellyseerr daneben an – das Passwort wird dafür einmal benutzt und nicht gespeichert. Nur wenn der Jellyseerr nachweislich zu diesem Jellyfin gehört: Er läuft auf demselben Rechner, oder in seinen Einstellungen ist genau diese Jellyfin-Adresse eingetragen (eine geratene Nachbaradresse wie `jellyseerr.synology.me` kann einem Fremden gehören). Nie bei Konten mit begrenzten gleichzeitigen Anmeldungen, weil Jellyseerrs Prüfung dort dauerhaft eine davon belegt. Bei Quick Connect und bei schon gespeicherten Profilen kennt Jelly kein Passwort; dort bleibt „Jellyseerr verbinden".
- Ohne Verbindung zeigt der Tab nur „Verbinde deinen Jellyseerr-Server" mit Erklärung.
- Die Adresse findet Jelly meist selbst: neben `jellyfin.example.com` werden `jellyseerr.`, `seerr.`, `requests.` usw. und Port 5055 auf demselben Rechner probiert.
- Anmeldung mit dem Jellyfin-Konto (Benutzername vorausgefüllt) oder einem Jellyseerr-Konto per E-Mail. Jelly speichert nur die Sitzung im Schlüsselbund, pro Profil; „Jellyseerr trennen" unter Einstellungen.
- Jellyseerr meldet sich zur Prüfung selbst bei Jellyfin an und belegt dort eine Sitzung, bis der Jellyfin-Server neu startet. Bei Konten mit begrenzten gleichzeitigen Anmeldungen kann das Verbinden deshalb scheitern; Jelly erklärt das dann.
- **Wünschen mit Optionen:** „Wünschen“ gedrückt halten (Apple TV: Taste halten) zeigt die Qualitätsprofile direkt, „Alle Optionen …“ dazu Server, Ordner und 4K. Auch im Menü der Karten. Nur für Konten, denen Jellyseerr das erlaubt (Admin, „Anfragen verwalten“ oder „Erweiterte Anfragen“; 4K mit eigener Berechtigung) – bei anderen ignoriert Jellyseerr die Angaben. Was nicht gewählt ist, folgt den Standardwerten in Jellyseerr.
- **Einstellungen für Admins** (Zahnrad in „Erkunden“ oder Einstellungen › Jellyseerr): Qualitätsprofil, Ordner, Anime-Vorgaben und Suchverhalten je Radarr- und Sonarr-Server, Optionen für Wünsche, Abgleiche sofort starten. Beim Speichern schickt Jelly den ganzen Eintrag zurück, auch Felder, die es nicht kennt.
- **Indexer** kennt Jellyseerr nicht, sie liegen in Radarr und Sonarr. Jelly spricht dafür direkt mit ihnen; Adresse und API-Schlüssel kommen aus Jellyseerrs Einstellungen, werden nicht gespeichert und nur an Adressen im Heimnetz (oder VPN) oder per https geschickt. An- und ausschalten, Priorität und Verbindungstest; neue Indexer richtet man in Radarr, Sonarr oder Prowlarr ein.
- **Server & Updates:** zeigt die Versionen und was neuer ist. Radarr und Sonarr aktualisieren sich auf Knopfdruck, wenn sie nicht in Docker laufen, ebenso Jellyfin-Plugins (mit Neustart). Jellyfin und Jellyseerr haben keine Schnittstelle, um sich selbst zu aktualisieren. Ob es ein neueres Jellyfin gibt, weiß der Server nicht; dort steht nur die installierte Version.

## Bedienung im Player (Siri Remote)

| Taste | Aktion |
| --- | --- |
| Klick / Play-Pause | Pause und weiter; beim Spulen springen; bei eingeblendetem Hinweis Intro überspringen bzw. nächste Folge |
| Links / Rechts (Rand klicken) | −10 s / +10 s, mehrfaches Drücken wird addiert |
| Wischen auf dem Touchpad (pausiert) | Stufenlos spulen mit Zeit- und (wenn vom Server erzeugt) Bildvorschau |
| Nach unten | Panel: Untertitel (mit Größe, Hintergrund, Farbe), Audio (mit Ausgabeformat), Geschwindigkeit, Qualität, Kapitel, Synchronisation, Info |
| Nach oben | Steuerleiste einblenden; ist sie schon da: „Was wurde gesagt?“ |
| Zurück | Panel schließen → Spulen abbrechen → Steuerleiste ausblenden → Player verlassen |

Vorschaubilder beim Spulen kommen aus Jellyfins Trickplay-Funktion (Dashboard › Bibliotheken › Trickplay-Bilder extrahieren).

## Gemeinsam schauen, Fernbedienung, Profile (seit 2.0)

- **Anmelden per iPhone:** Der Quick-Connect-Bildschirm des Apple TV zeigt einen QR-Code (`jelly://signin?server=…&code=…`). Jelly auf dem iPhone öffnet ihn und bestätigt den Code mit dem dort angemeldeten Profil (`QuickConnect/Authorize`).
- **Fernbedienung:** Solange Jelly offen ist, hält es eine Leitung zum Server (`Jelly/Core/SessionLink.swift`, WebSocket mit dem Token im Header) und meldet sich als steuerbarer Player. Auf dem iPhone bietet die Detailseite „Auf Apple TV abspielen“ und danach eine Fernbedienung. Sie kann Folgen wechseln, Intro überspringen, Ton- und Untertitelspur wählen (`JellyMobile/Together/RemoteSheet.swift`); die Zeit läuft zwischen den Meldungen des Servers weiter (`RemoteTimeline`).
- **Systemsteuerung und AirPlay** (`Jelly/Player/SystemPlayback.swift`): Titel, Bild und Tasten für Sperrbildschirm, Kontrollzentrum, Dynamic Island, Mac-Medientasten und die Fernbedienung, die ein iPhone für das Apple TV zeigt. Zeigt ein AirPlay-Empfänger das Bild, läuft der Film bei gesperrtem iPhone weiter und die Untertitel gehen mit. Im Simulator: `JELLY_AIRPLAY=<Name>`.
- **SyncPlay** (`Jelly/Core/SyncPlay.swift`, in den Einstellungen unter Extras einzuschalten): Gruppen auf dem Server; der Server gibt Start, Pause und Sprünge vor, jeder Player meldet, wann er bereit ist.
- **SharePlay** (`Jelly/Core/SharePlay.swift`): In einem FaceTime-Anruf fragt „Abspielen“, ob für alle gestartet wird. Braucht die Fähigkeit „Group Activities“ an der Bundle-ID (Entwickler-Account); das Release-Skript signiert sie nur mit, wenn das Profil sie gewährt.
- **Kinderprofil** (`Jelly/Core/KidsPIN.swift`, `KidsMode.swift`): Altersgrenze aus der Bewertungsliste des Servers, PIN im Schlüsselbund. Einstellungen, Profilwechsel und Erkunden brauchen den PIN.
- **Apple-TV-Benutzer:** Jelly läuft als der aktive Apple-TV-Benutzer (`runs-as-current-user`). Einstellungen und das aktive Profil sind dadurch pro Person getrennt, die Anmeldungen liegen im gemeinsamen Schlüsselbund (`SecureStore`).
- **Optional:** Titelmusik, HomeKit-Szenen (Apple TV), nächste Folgen automatisch laden und Mitteilung bei erfüllten Wünschen (iPhone/iPad).
- **Vorschläge von Jellyseerr (optional, Einstellungen › Jellyseerr):** „Das könnte dir auch gefallen“ zeigt nach den Titeln der Bibliothek auch, was TMDB zu dem Film oder der Serie empfiehlt und noch nicht auf dem Server liegt – mit Plus markiert, per Klick auf die Jellyseerr-Seite, per Kartenmenü (lange drücken) direkt gewünscht. Braucht die TMDB-Nummer des Titels aus Jellyfin; im Kinderprofil aus. Im Simulator schaltet das Startargument `-seerrSuggestions YES` es ein.
- **Filmreihen und Personen** (mit „Vorschläge von Jellyseerr“): Die Seite eines Films zeigt die fehlenden Teile seiner Filmreihe („Fehlt noch: …“, mit „Alle wünschen“), die Seite einer Person ihre weiteren Filme und Serien („Noch nicht in deiner Mediathek“).
- **Filmreihen gruppieren** (an, abschaltbar im Filtermenü der Filmliste und unter Einstellungen › Bibliothek): Filme, die der Server als Sammlung führt, erscheinen in Filmlisten als ein Eintrag (`CollapseBoxSetItems`). Im Simulator abschalten mit `-groupCollections NO`.
- **Einschlaf-Timer** im Player (Reiter „Einschlaf-Timer“): pausiert nach 15–60 Minuten oder spielt nach dem laufenden Titel nichts mehr ab. Test: `JELLY_SLEEP=<Sekunden>`, `JELLY_PANEL=sleep`.
- **Mitteilung bei neuen Folgen** (iPhone/iPad, Einstellungen › Mitteilungen, aus): Die Hintergrundaktualisierung von „Dein Wunsch ist da“ meldet auch neue Folgen von Serien, die das Profil gerade schaut (`Jelly/Core/EpisodeWatcher.swift`).
- **Einstellungen** sind Oberpunkte mit eigenen Seiten (Profile & Server, Wiedergabe, Untertitel, Bibliothek, Mitteilungen, Jellyseerr, Info); auf iPhone/iPad öffnet `JELLY_SETTINGS=account|playback|subtitles|library|hidden|notifications|jellyseerr|subscription|info` eine Seite direkt.
- **Widget, Siri, Handoff:** Ziel `JellyWidgets` (Widget „Weiterschauen“, Download-Live-Aktivität), `JellyMobile/Intents` (App Intents, Handoff, Spotlight).

## Gleich auf allen Geräten

Was Jellyfin nicht kennt (ausgeblendete Titel, „Meine Liste“, Ton und Untertitel je Serie), legt Jelly im Konto des Profils auf dem eigenen Jellyfin-Server ab: je eine Liste als JSON in `CustomPrefs.document` von `DisplayPreferences/{jelly-hidden|jelly-list|jelly-tracks}?client=Jelly`. Jeder Eintrag trägt die Zeit seiner letzten Änderung in Serverzeit, von zwei Ständen gilt der neuere, Gelöschtes bleibt 90 Tage vermerkt (`Jelly/Core/SyncDocument.swift`). Angezeigt wird immer die Kopie auf dem Gerät; verglichen wird beim Start, bei der Rückkehr in die App und kurz nach einer Änderung (`SyncCenter.swift`). Nimmt der Server nichts an, gilt alles nur auf diesem Gerät. Abmelden löscht die Kopie auf dem Gerät, die auf dem Server bleibt. Hat der Server die Anmeldung beendet, bleibt die Kopie auf dem Gerät noch 30 Tage.

## Mac

Ziel `JellyMac`: die Bildschirme der iPhone- und iPad-App in einem Mac-Fenster. Ein natives macOS-Ziel, weil FFmpeg in der Player-Engine keine Mac-Catalyst-Variante hat; `JellyMac/MacCompat.swift` stellt bereit, was die geteilten Bildschirme aus UIKit erwarten. Für den Mac App Store ist zusätzlich ein Zertifikat „Mac Installer Distribution“ nötig, siehe `Scripts/asc_certificate.py`.

## Prüfen

```sh
# Kernlogik ohne tvOS-Runtime
xcrun swiftc -parse-as-library Jelly/Core/Models.swift Jelly/Core/JellyfinClient.swift Jelly/Core/PlaybackSupport.swift \
  Jelly/Core/ServerDiscovery.swift Jelly/Core/IMDbRatings.swift Jelly/Core/NetworkProbe.swift Jelly/Core/Diagnostics.swift Jelly/Core/IntroDetector.swift Jelly/Core/Seerr.swift Jelly/Core/SeerrAdmin.swift Jelly/Core/Servarr.swift Jelly/Core/JellyfinAdmin.swift Jelly/Core/RemoteSubtitles.swift Jelly/Core/Access.swift Jelly/Core/Downloads.swift Jelly/Core/KidsPIN.swift Jelly/Core/SecureStore.swift Jelly/Core/EpisodeWatcher.swift Jelly/Core/Artwork.swift Jelly/Core/ServerMerge.swift Jelly/Core/RemoteTimeline.swift Jelly/Core/SyncDocument.swift Jelly/Core/SyncCenter.swift Jelly/Core/HiddenTitles.swift Jelly/Core/TrackRules.swift Jelly/Core/Replay.swift Jelly/Core/SubtitleLane.swift Jelly/Core/PreparedEpisode.swift Jelly/Core/OfflineViewings.swift Jelly/Core/Extras.swift Jelly/Core/Bookmark.swift Jelly/Core/PlaybackSpeed.swift Jelly/Shared/LibraryFilters.swift Scripts/CoreChecks.swift -o /tmp/jelly-core-checks && /tmp/jelly-core-checks

# Gerätebuild ohne Signierung
xcodebuild -project Jelly.xcodeproj -scheme Jelly -configuration Release -destination 'generic/platform=tvOS' CODE_SIGNING_ALLOWED=NO build
```

**Auf dem Fernseher:** Einstellungen › Diagnose › Diagnose-Overlay zeigt im Player live Weg, Datei, tatsächliches Ausgabe-Bild und -Ton, ankommende Datenrate, gemessene Leitung, Bedarf, Puffer, Hänger, verlorene Bilder und A/V-Sync samt Klartext-Urteil. Dort gibt es auch das Protokoll; die ausführliche Verbindungsanalyse liegt unter Einstellungen › Verbindung.

Diagnose-Protokoll per Terminal vom Apple TV holen (Gerätefähigkeiten, gewählter Wiedergabeweg, Messungen, Hänger, verlorene Bilder alle 30 s):

```sh
xcrun devicectl device copy from --device <UDID> --domain-type appDataContainer --domain-identifier net.dgtl24.jelly \
  --source Library/Caches/jelly-diagnostics.log --destination jelly-diagnostics.log
```

Fernbedienung im Simulator ohne Simulator.app: `Scripts/simhid.m` schickt Tastendrücke über SimulatorKit (Pfeile = Touchpad-Richtungen, `select`, `menu`, `playpause`, `type:dune` tippt in Suchfelder):

```sh
clang -fobjc-arc -framework Foundation Scripts/simhid.m -o /tmp/simhid
/tmp/simhid <Simulator-UDID> down down select menu
```

XCTests (`JellyTests`) über Product › Test in Xcode. Für Simulator-Builds mit Schlüsselbund ad hoc signieren (`CODE_SIGN_IDENTITY=-`), sonst bleibt die Anmeldung nur bis zum Neustart erhalten.

Abläufe in der iPhone-App lassen sich im Simulator per Skript durchspielen: `Scripts/ui-ios.sh "<Startparameter>" "<Schritte>"` (Ziel `JellyUITests`, Schritte wie `tap:Filme;shot:filme` stehen in `JellyUITests/ScriptedUITest.swift`). `Scripts/sync-strings.sh` gleicht den Textkatalog nach dem Bauen mit dem Code ab.

Nur in Debug-Builds steuern Startparameter (`SIMCTL_CHILD_…` bei `simctl launch`) die App für Tests: `JELLY_SERVER`/`JELLY_USER`/`JELLY_PASSWORD` (Auto-Login), `JELLY_TAB`, `JELLY_OPEN`/`JELLY_PLAY` (Item-ID), `JELLY_PANEL` (optional Reiter), `JELLY_CONTROLS`, `JELLY_SCRUB` (Sekunden), `JELLY_SUBTITLE` (Index oder `ass`, -1 für aus), `JELLY_SECOND` (Index der zweiten Untertitel), `JELLY_REPLAY` (drückt nach so vielen Sekunden „Was wurde gesagt?“), `JELLY_FROM_END`, `JELLY_START` (Startposition in Sekunden), `JELLY_SPEED` (`0.75` bis `2`), `JELLY_PLAN` (`compact`: Server-Stream mit nur der gewählten Tonspur), `JELLY_LIMIT` (Mbit/s, startet wie von Jelly heruntergeregelt), `JELLY_UPGRADE_WAIT` (Sekunden bis zum Hochschalten statt 300), `JELLY_SCROLL_EPISODES`, `JELLY_SCREENSAVER`, `JELLY_ANALYSIS` (`1` startet die Verbindungsanalyse, `end` scrollt danach ans Ende), `JELLY_SIGN_OUT`, `JELLY_SECOND_SERVER` (Kopie des Kontos als zweiter Server „Testserver“), `JELLY_SEERR_PASSWORD` (meldet die Jellyseerr-Seite automatisch an), `JELLY_SEERR_SERVER` (öffnet „Erkunden“ direkt mit dieser Jellyseerr-Adresse, z. B. dem Test-Jellyseerr `Scripts/seerr-mock.py` auf `http://127.0.0.1:15055` mit Wünschen und laufenden Downloads), `JELLY_SEERR_AUTO` (erlaubt die automatische Jellyseerr-Anmeldung nach dem Login; ohne ihn lassen Debug-Builds sie aus, damit Testläufe keine Sitzung auf fremden Servern belegen). Im Simulator meldet der Player keinen Fortschritt an den Server, damit Tests die „Weiterschauen“-Positionen des Kontos nicht überschreiben; `JELLY_REPORT=1` schaltet das wieder ein.

## App Store

Die App-Store-Fassung wird mit einem Jahresabo freigeschaltet (14,99 € pro Jahr, die ersten 2 Wochen gratis) oder mit dem Einmalkauf „Jelly für immer“ (69,99 €, keine Verlängerung); beides gilt per Familienfreigabe für die ganze Familie (StoreKit 2, `Jelly/Core/Purchases.swift`, Angebot mit allen Pflichtangaben für Abos in `PaywallView` und `MobilePaywall`). Wer „Jelly für immer“ kauft, während sein Abo noch läuft, bekommt den Hinweis, das Abo zu kündigen – Apple beendet es nicht von selbst. Kaufsperre und IMDb-freie Bewertungen gibt es nur mit dem Build-Schalter `APPSTORE` (`SWIFT_ACTIVE_COMPILATION_CONDITIONS`), den nur der Store-Build setzt; Builds aus dem Quellcode laufen ohne Sperre. Zum Testen der Oberfläche in Debug-Builds: `JELLY_ACCESS=none|trial|active|expired|lifetime|lifetime-renews`, mit `JELLY_PAYWALL=1` öffnet sich das Angebot nach der Anmeldung.

Lizenzen: AetherEngine und FFmpeg unter LGPL, ohne Lizenzkosten. Store-Texte, Screenshots und die Skripte für die Veröffentlichung gehören nicht zu diesem Repository. In der App: Einstellungen › Info › Open-Source-Lizenzen und Datenschutz.

## Sprachen

Jelly ist auf Deutsch, Englisch, Französisch, Spanisch, Italienisch, Niederländisch, Portugiesisch (Brasilien), Dänisch, Schwedisch, Polnisch, Türkisch, Tschechisch, Norwegisch, Ungarisch, Ukrainisch und Finnisch und folgt der Sprache des Geräts; jede andere Sprache bekommt Englisch. Deutsch ist die Ausgangssprache: Die Texte stehen deutsch im Code (`Text("…")`, `String(localized: "…")`), die Übersetzungen in `Jelly/Localizable.xcstrings` und `JellyTopShelf/Localizable.xcstrings` (Mehrzahl als Plural-Varianten), die Info.plist-Texte in den `InfoPlist.xcstrings`. Neue oder geänderte Texte holt man so heraus und wieder hinein:

```sh
xcodebuild -exportLocalizations -project Jelly.xcodeproj -scheme Jelly -localizationPath /tmp/jelly-loc -exportLanguage en \
  -derivedDataPath .build/loc -sdk appletvsimulator CODE_SIGN_IDENTITY=- EXCLUDED_ARCHS=x86_64
# en.xliff übersetzen, dann:
xcodebuild -importLocalizations -project Jelly.xcodeproj -localizationPath /tmp/jelly-loc/en.xcloc
```

Im Simulator testet man eine Sprache mit `xcrun simctl launch <UDID> de.jelly.tv -AppleLanguages "(en)" -AppleLocale en_US`. Das statische Top-Shelf-Bild enthält bewusst keinen Satz, weil es nicht sprachabhängig sein kann.

## Grenzen

- tvOS gibt TrueHD und DTS nie als Bitstream aus: Atmos aus TrueHD und DTS:X kommen als verlustfreies Mehrkanal-PCM ohne Objekte an. AetherEngine könnte die Objekte über die optionalen Paket-Traits `TrueHDObjectAudio` und `DTSXObjectAudio` als Apple Positional Audio ausgeben, das volle Profil 7 über `DualLayerDolbyVision`. Diese Teile bleiben bewusst aus: Sie können Patentlizenzen von Dolby bzw. Xperi (DTS) erfordern, die der Anbieter selbst tragen müsste (so der Hinweis der Engine).
- Dolby Vision Profil 7 (UHD-Blu-ray) läuft als Profil 8.1, die Erweiterungsebene (FEL) entfällt dabei. Ohne Dolby-Vision-Decoder (Simulator, Apple TV HD) läuft die HDR10-Basis.
- AV1 decodiert ohne AV1-Hardware in Software (dav1d); ob 4K-AV1 flüssig läuft, zeigt die Diagnose (`perf … dropped`).
- Beim ersten Laden extrahiert der Server eingebettete Untertitel aus der ganzen Datei; das kann bei großen Dateien dauern (die App zeigt einen Hinweis).
- Musik und Live-TV sind nicht umgesetzt (auf dem Testserver nicht vorhanden).

## Lizenz

Jellys eigener Code steht unter der [Mozilla Public License 2.0](LICENSE) – © 2026 DGTL Solutions GmbH. Die eingebundenen Bibliotheken behalten ihre Lizenzen: AetherEngine (LGPL-3.0 mit App-Store-Ausnahme), FFmpeg mit dav1d, zimg und ZVBI (LGPL-2.1 ohne GPL-Teile, als dynamische Frameworks), libdovi (MIT), libass mit FreeType, HarfBuzz, FriBidi und libunibreak. Alle Texte stehen in `Jelly/Resources/Licenses/` und in der App unter Einstellungen › Info › Open-Source-Lizenzen. Weil Jellys Quellcode offen ist, lässt sich die App auch mit geänderten Fassungen der statisch gelinkten LGPL-Bibliotheken (FriBidi in libass) neu bauen, wie die LGPL es verlangt.

## Quellen

- [AetherEngine](https://github.com/superuser404notfound/AetherEngine) · [FFmpegBuild](https://github.com/superuser404notfound/FFmpegBuild) · [libass-build](https://github.com/mpvkit/libass-build)
- [Jellyfin-Wiedergabemodi](https://jellyfin.org/docs/general/post-install/transcoding/)
- [Jellyfin PlaybackInfo API](https://typescript-sdk.jellyfin.org/interfaces/generated-client.MediaInfoApiGetPostedPlaybackInfoRequest.html)
