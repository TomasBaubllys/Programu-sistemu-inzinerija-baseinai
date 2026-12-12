-- Baseino užsiėmimų valdymo sistema. Pagrindinių transakcijų SQL tekstas.
-- DBVS: PostgreSQL 16. Lentelės sukuriamos failu schema.sql.
-- Transakcijų numeriai T-1..T-10 sutampa su lentele "Pagrindinės
-- transakcijos" skyriuje "Duomenų bazės projektas".
--
-- Žymėjimas: :vardas yra reikšmė, kurią pateikia serveris (psql kintamasis).
-- Pavyzdžiui, :uzsiemimas yra užsiėmimo id, o :'pradzia' yra laiko tekstas.
-- Komentarai, prasidedantys žodžiu "Serveris", rodo, ką serveris tikrina
-- tarp sakinių ir kokią API klaidą grąžina. Tada jis vykdo ROLLBACK.
--
-- Bendros taisyklės:
--   Izoliacijos lygis READ COMMITTED, jei nenurodyta kitaip.
--   Pirmiausia užrakinama užsiėmimo eilutė, tik tada keičiamos rezervacijos.
--   Kelis užsiėmimus užrakinant, jie užrakinami didėjančia id tvarka.
--   Aklavietės klaidos (40P01) atveju serveris transakciją kartoja vieną kartą.
--   Laiškai įrašomi į laisku_eile toje pačioje transakcijoje. Juos išsiunčia
--   fono darbas J-4 (T-10) tik po patvirtinimo.

-- =====================================================================
-- T-1 Rezervavimas ir dalyvio priskyrimas (PA-09, PA-11, NFR-25)
-- =====================================================================
-- Serveris prieš transakciją patikrina, ar paskyra aktyvi (S1).
BEGIN;
SELECT busena, pradzia, vietu_skaicius
  FROM uzsiemimas
 WHERE id = :uzsiemimas
   FOR UPDATE;
-- Serveris: S2. Jei busena <> 'suplanuotas' arba pradzia <= now(),
-- 409 SESSION_STARTED_OR_CANCELLED.
SELECT id
  FROM rezervacija
 WHERE uzsiemimas_id = :uzsiemimas AND dalyvis_id = :dalyvis
   AND busena = 'aktyvi';
-- Serveris: S3. Jei rasta, COMMIT ir 200 su esama rezervacija.
SELECT count(*)
  FROM rezervacija
 WHERE uzsiemimas_id = :uzsiemimas AND busena = 'aktyvi';
-- Serveris: S4. Jei count >= vietu_skaicius, 409 NO_FREE_SEATS.
INSERT INTO rezervacija (uzsiemimas_id, dalyvis_id, uzregistravo_id,
                         uzregistravo_vaidmuo)
VALUES (:uzsiemimas, :dalyvis, :naudotojas, :'vaidmuo')
RETURNING id;
COMMIT;
-- Treneris priskiria dalyvį ta pačia transakcija su vaidmeniu 'treneris'.
-- Tada S2 tikrina tik tai, kad užsiėmimas neuždarytas (409 SESSION_CLOSED).

-- =====================================================================
-- T-2 Rezervacijos atšaukimas ir dalyvio pašalinimas (PA-10, PA-11)
-- =====================================================================
BEGIN;
SELECT busena, pradzia
  FROM uzsiemimas
 WHERE id = :uzsiemimas
   FOR UPDATE;
-- Serveris: dalyvis atšaukia tik iki pradžios, kitaip 409 CANCEL_TOO_LATE.
UPDATE rezervacija
   SET busena = 'atsaukta', atsaukta = now(),
       atsauke_id = :naudotojas, atsauke_vaidmuo = :'vaidmuo'
 WHERE id = :rezervacija AND uzsiemimas_id = :uzsiemimas
   AND busena = 'aktyvi'
RETURNING id;
-- Serveris: jei atnaujinta 0 eilučių, 409 RESERVATION_NOT_ACTIVE.
COMMIT;
-- Treneris ar administratorius pašalina dalyvį tuo pačiu sakiniu,
-- tik busena = 'pasalinta'.

-- =====================================================================
-- T-3 Užsiėmimo kūrimas ir keitimas (PA-06..PA-08)
-- =====================================================================
-- Kūrimas. Nustatymai perimami iš erdvės profilio.
BEGIN;
SELECT vietu_skaicius
  FROM sporto_erdve
 WHERE id = :erdve
   FOR SHARE;
-- Serveris: užsiėmimo vietų negali būti daugiau nei erdvės vietų (API N-14).
-- Bendras užraktas neleidžia tuo metu sumažinti erdvės vietų.
WITH u AS (
    INSERT INTO uzsiemimas (versija_id, erdve_id, treneris_id, pavadinimas,
                            tipas, rezimas, vietu_skaicius, pradzia,
                            trukme_min, pabaiga)
    VALUES (:versija, :erdve, :treneris, :'pavadinimas',
            'grupinis', 'su_treneriu', :vietos, :'pradzia',
            :trukme, :'pradzia'::timestamptz + make_interval(mins => :trukme))
    RETURNING id, erdve_id
)
INSERT INTO uzsiemimo_nustatymai (uzsiemimas_id, vaizdo_nustatymai,
                                  garso_nustatymai)
SELECT u.id, p.vaizdo_raiska, p.garso_raiska
  FROM u JOIN erdves_profilis p ON p.erdve_id = u.erdve_id
RETURNING uzsiemimas_id;
-- Persidengimą erdvėje ir treneriui atmeta išimties apribojimai (23P01).
COMMIT;

-- Keitimas. Dalyviams su aktyvia rezervacija į eilę įrašomas laiškas L-2.
BEGIN;
SELECT busena, pradzia, vietu_skaicius
  FROM uzsiemimas
 WHERE id = :uzsiemimas
   FOR UPDATE;
-- Serveris: jei busena <> 'suplanuotas' arba užsiėmimas prasidėjo,
-- 409 SESSION_NOT_EDITABLE. Naujas vietų skaičius negali būti mažesnis
-- už aktyvių rezervacijų skaičių.
UPDATE uzsiemimas
   SET pradzia = :'nauja_pradzia',
       pabaiga = :'nauja_pradzia'::timestamptz + make_interval(mins => trukme_min),
       turinys_parengtas = false,
       atnaujinta = now()
 WHERE id = :uzsiemimas;
INSERT INTO laisku_eile (unikalumo_raktas, laiskas, naudotojas_id, duomenys)
SELECT 'change:' || u.id || ':'
           || (extract(epoch FROM u.atnaujinta) * 1000000)::bigint
           || ':' || r.id,
       'L-2', d.naudotojas_id,
       jsonb_build_object('sessionId', u.id, 'reservationId', r.id)
  FROM uzsiemimas u
  JOIN rezervacija r ON r.uzsiemimas_id = u.id AND r.busena = 'aktyvi'
  JOIN dalyvio_profilis d ON d.id = r.dalyvis_id
 WHERE u.id = :uzsiemimas;
COMMIT;

-- =====================================================================
-- T-4 Užsiėmimo atšaukimas (FR-41)
-- =====================================================================
BEGIN;
SELECT busena, pradzia
  FROM uzsiemimas
 WHERE id = :uzsiemimas
   FOR UPDATE;
-- Serveris: jei busena <> 'suplanuotas' arba užsiėmimas prasidėjo,
-- 409 SESSION_NOT_EDITABLE.
UPDATE uzsiemimas
   SET busena = 'atsauktas', atnaujinta = now()
 WHERE id = :uzsiemimas;
WITH a AS (
    UPDATE rezervacija
       SET busena = 'atsaukta', atsaukta = now(),
           atsauke_id = :naudotojas, atsauke_vaidmuo = :'vaidmuo'
     WHERE uzsiemimas_id = :uzsiemimas AND busena = 'aktyvi'
    RETURNING id, dalyvis_id
)
INSERT INTO laisku_eile (unikalumo_raktas, laiskas, naudotojas_id, duomenys)
SELECT 'cancel:' || :uzsiemimas || ':' || a.id, 'L-3', d.naudotojas_id,
       jsonb_build_object('sessionId', :uzsiemimas, 'reservationId', a.id)
  FROM a JOIN dalyvio_profilis d ON d.id = a.dalyvis_id;
COMMIT;

-- =====================================================================
-- T-5 Trenerio komanda (PA-15)
-- =====================================================================
-- Komanda keičia būseną tik tada, kai būsenos versija nepasikeitė.
-- Žurnalo įrašas atsiranda tik tada, kai būsena pakeista.
-- Serveris: jei grąžinta 0 eilučių, komanda atmetama
-- (STATE_VERSION_MISMATCH arba CONTENT_NOT_READY pagal esamą eilutę).
-- Pradžia:
BEGIN;
WITH u AS (
    UPDATE uzsiemimas
       SET busena = 'vykdomas', faktine_pradzia = now(),
           busenos_versija = busenos_versija + 1, atnaujinta = now()
     WHERE id = :uzsiemimas AND busenos_versija = :bazine_versija
       AND busena = 'suplanuotas' AND turinys_parengtas
    RETURNING id, busenos_versija
)
INSERT INTO vykdymo_zurnalas (uzsiemimas_id, ivykis, treneris_id)
SELECT id, 'session_started', :treneris FROM u
RETURNING (SELECT busenos_versija FROM u);
COMMIT;

-- Pabaiga. Aktyvios rezervacijos tampa užbaigtomis.
BEGIN;
WITH u AS (
    UPDATE uzsiemimas
       SET busena = 'uzbaigtas', faktine_pabaiga = now(),
           busenos_versija = busenos_versija + 1, atnaujinta = now()
     WHERE id = :uzsiemimas AND busenos_versija = :bazine_versija
       AND busena IN ('vykdomas', 'pristabdytas', 'vykdomas_be_rysio')
    RETURNING id, busenos_versija
), r AS (
    UPDATE rezervacija
       SET busena = 'uzbaigta'
     WHERE uzsiemimas_id IN (SELECT id FROM u) AND busena = 'aktyvi'
)
INSERT INTO vykdymo_zurnalas (uzsiemimas_id, ivykis, treneris_id)
SELECT id, 'session_ended', :treneris FROM u
RETURNING (SELECT busenos_versija FROM u);
COMMIT;

-- =====================================================================
-- T-6 Grotuvo įvykis
-- =====================================================================
-- Pakartotas pranešimas su tuo pačiu id neįrašomas ir nieko nekeičia.
-- Pavyzdys: programa baigėsi, todėl užsiėmimas užbaigiamas.
BEGIN;
WITH z AS (
    INSERT INTO vykdymo_zurnalas (uzsiemimas_id, ivykis, laikas, pranesimo_id)
    VALUES (:uzsiemimas, 'program_finished', :'ivykio_laikas', :'pranesimo_id')
    ON CONFLICT (pranesimo_id) DO NOTHING
    RETURNING uzsiemimas_id
), u AS (
    UPDATE uzsiemimas
       SET busena = 'uzbaigtas', faktine_pabaiga = :'ivykio_laikas',
           busenos_versija = busenos_versija + 1, atnaujinta = now()
     WHERE id IN (SELECT uzsiemimas_id FROM z)
       AND busena IN ('vykdomas', 'pristabdytas', 'vykdomas_be_rysio')
    RETURNING id
)
UPDATE rezervacija
   SET busena = 'uzbaigta'
 WHERE uzsiemimas_id IN (SELECT id FROM u) AND busena = 'aktyvi';
COMMIT;

-- =====================================================================
-- T-7 Naujos programos versijos išsaugojimas (PA-05, FR-33)
-- =====================================================================
BEGIN;
SELECT id
  FROM uzsiemimo_programa
 WHERE id = :programa
   FOR UPDATE;
UPDATE programos_versija
   SET busena = 'ankstesne'
 WHERE programa_id = :programa AND busena = 'aktuali';
-- Serveris įterpia visus etapus ir pratimus. Čia parodytas vienas etapas
-- su vienu pratimu.
WITH v AS (
    INSERT INTO programos_versija (programa_id, treneris_id, versijos_nr)
    SELECT :programa, :treneris, max(versijos_nr) + 1
      FROM programos_versija
     WHERE programa_id = :programa
    RETURNING id
), e AS (
    INSERT INTO programos_etapas (versija_id, eiles_nr, trukme_s)
    SELECT v.id, 1, 300 FROM v
    RETURNING id
)
INSERT INTO etapo_pratimas (etapas_id, pratimas_id, eiles_nr)
SELECT e.id, :pratimas, 1 FROM e;
UPDATE uzsiemimo_programa
   SET atnaujinta = now()
 WHERE id = :programa;
COMMIT;

-- =====================================================================
-- T-8 Lankomumo žymėjimas (PA-12, NFR-26)
-- =====================================================================
BEGIN;
SELECT busena, pradzia
  FROM uzsiemimas
 WHERE id = :uzsiemimas
   FOR UPDATE;
-- Serveris: jei užsiėmimas neprasidėjo arba atšauktas,
-- 409 ATTENDANCE_NOT_ALLOWED. Rezervacija turi būti šio užsiėmimo ir
-- neatšaukta prieš pradžią, kitaip 409 RESERVATION_NOT_MARKABLE.
INSERT INTO lankomumo_irasas (rezervacija_id, dalyvavo, pazymejo_id)
VALUES (:rezervacija, :dalyvavo, :treneris)
ON CONFLICT (rezervacija_id) DO UPDATE
   SET dalyvavo = EXCLUDED.dalyvavo, pataisyta = now()
 WHERE lankomumo_irasas.dalyvavo IS DISTINCT FROM EXCLUDED.dalyvavo;
-- Pataisymas pakeičia tik reikšmę ir pataisymo laiką. Pirmasis žymėjimas
-- ir jį atlikęs treneris lieka.
COMMIT;

-- =====================================================================
-- T-9 Paskyros išjungimas (PA-02, FR-09)
-- =====================================================================
BEGIN;
SELECT busena
  FROM naudotojas
 WHERE id = :naudotojas
   FOR UPDATE;
UPDATE naudotojas
   SET busena = 'neaktyvi', deaktyvuota = now()
 WHERE id = :naudotojas AND busena = 'aktyvi';
-- Dalyvio neprasidėję užsiėmimai užrakinami didėjančia id tvarka.
SELECT u.id
  FROM uzsiemimas u
  JOIN rezervacija r ON r.uzsiemimas_id = u.id AND r.busena = 'aktyvi'
  JOIN dalyvio_profilis d ON d.id = r.dalyvis_id
 WHERE d.naudotojas_id = :naudotojas AND u.pradzia > now()
 ORDER BY u.id
   FOR UPDATE OF u;
UPDATE rezervacija r
   SET busena = 'atsaukta', atsaukta = now(),
       atsauke_id = :administratorius, atsauke_vaidmuo = 'administratorius'
  FROM uzsiemimas u, dalyvio_profilis d
 WHERE r.uzsiemimas_id = u.id AND r.dalyvis_id = d.id
   AND d.naudotojas_id = :naudotojas AND r.busena = 'aktyvi'
   AND u.pradzia > now();
UPDATE prisijungimo_sesija
   SET baigta = now(), priezastis = 'deaktyvuota'
 WHERE naudotojas_id = :naudotojas AND baigta IS NULL;
INSERT INTO administratoriaus_zurnalas (atliko_id, veiksmas, paveiktas_id)
VALUES (:administratorius, 'user_deactivated', :naudotojas);
COMMIT;

-- =====================================================================
-- T-10 Laiško paėmimas siųsti (fono darbas J-4)
-- =====================================================================
-- Keli darbo egzemplioriai to paties laiško nepaima (SKIP LOCKED).
BEGIN;
SELECT id, laiskas, naudotojas_id, duomenys, bandymai
  FROM laisku_eile
 WHERE busena = 'laukia' AND kitas_bandymas <= now()
 ORDER BY kitas_bandymas
 LIMIT 10
   FOR UPDATE SKIP LOCKED;
-- Serveris siunčia kiekvieną paimtą laišką. Pavykus:
UPDATE laisku_eile
   SET busena = 'issiustas', issiusta = now(), bandymai = bandymai + 1
 WHERE id = :laiskas;
-- Nepavykus: iki 3 pakartojimų, praėjus 10, 40 ir 120 min nuo įrašymo.
UPDATE laisku_eile
   SET bandymai = bandymai + 1,
       busena = CASE WHEN bandymai + 1 >= 4 THEN 'nepavyko' ELSE 'laukia' END,
       kitas_bandymas = CASE WHEN bandymai + 1 >= 4 THEN kitas_bandymas
           ELSE sukurta + make_interval(mins => (ARRAY[10, 40, 120])[bandymai + 1])
       END
 WHERE id = :nepavykes_laiskas;
COMMIT;

-- =====================================================================
-- J-6 Duomenų saugojimas (NFR-05, NFR-07, NFR-08, NFR-42)
-- =====================================================================
-- Kasdien 3:00. Kiekvienas žingsnis yra atskira transakcija.

-- 1. Paskyros, išjungtos daugiau nei prieš 3 mėnesius. Kiekvienai paskyrai
-- pirmiausia įrašas registre privatumo_registras (žr. žemiau), tada:
SELECT id
  FROM naudotojas
 WHERE busena = 'neaktyvi' AND deaktyvuota < now() - interval '3 months';
BEGIN;
SELECT istrinti_naudotoja(:istrinamas);
COMMIT;

-- 2. Rezervacijos ir lankomumas, senesni nei 3 metai, anonimizuojami.
BEGIN;
UPDATE rezervacija r
   SET dalyvis_id = NULL, uzregistravo_id = NULL, atsauke_id = NULL,
       anonimizuota = now()
  FROM uzsiemimas u
 WHERE r.uzsiemimas_id = u.id AND r.anonimizuota IS NULL
   AND u.pradzia < now() - interval '3 years';
UPDATE lankomumo_irasas l
   SET pazymejo_id = NULL
  FROM rezervacija r JOIN uzsiemimas u ON u.id = r.uzsiemimas_id
 WHERE l.rezervacija_id = r.id AND l.pazymejo_id IS NOT NULL
   AND u.pradzia < now() - interval '3 years';
COMMIT;

-- 3. Vykdymo žurnalas, senesnis nei 3 metai, ištrinamas.
BEGIN;
DELETE FROM vykdymo_zurnalas z
 USING uzsiemimas u
 WHERE z.uzsiemimas_id = u.id AND u.pradzia < now() - interval '3 years';
COMMIT;

-- 4. Asmeninės programos praėjus 3 mėnesiams po uždarymo ištrinamos kartu
-- su įvertinimu. Pratimai, rekomendacijos ir užduotys ištrinami kaskadiškai.
BEGIN;
WITH p AS (
    DELETE FROM asmenine_programa
     WHERE uzdaryta < now() - interval '3 months'
    RETURNING ivertinimas_id
)
DELETE FROM ivertinimas WHERE id IN (SELECT ivertinimas_id FROM p);
COMMIT;

-- 5. Kiti terminai.
BEGIN;
DELETE FROM administratoriaus_zurnalas WHERE ivyko < now() - interval '3 years';
DELETE FROM laisku_eile
 WHERE busena IN ('issiustas', 'nepavyko') AND sukurta < now() - interval '90 days';
DELETE FROM prisijungimo_sesija
 WHERE baigta < now() - interval '30 days';
DELETE FROM atnaujinimo_zetonas
 WHERE panaudotas < now() - interval '30 days';
DELETE FROM slaptazodzio_atkurimas
 WHERE galioja_iki < now() - interval '30 days';
COMMIT;

-- =====================================================================
-- Ištrynimo pakartojimas atkūrus atsarginę kopiją (NFR-08, NFR-49)
-- =====================================================================
-- Atskira duomenų bazė privatumo_registras, kuri neatkuriama kartu su
-- pagrindine. Joje nėra asmens duomenų.
--
--   CREATE TABLE istrynimo_registras (
--       naudotojas_id bigint PRIMARY KEY,
--       ivykdyta      timestamptz NOT NULL DEFAULT now()
--   );
--
-- Prieš ištrinant paskyrą registre:
--   INSERT INTO istrynimo_registras (naudotojas_id) VALUES (:istrinamas)
--   ON CONFLICT (naudotojas_id) DO NOTHING;
-- Kasdien registre:
--   DELETE FROM istrynimo_registras WHERE ivykdyta < now() - interval '90 days';
--
-- Atkūrus kopiją ir prieš atveriant sistemą, kiekvienam registro
-- naudotojui, kuris yra atkurtoje bazėje:
BEGIN;
UPDATE naudotojas
   SET busena = 'neaktyvi', deaktyvuota = coalesce(deaktyvuota, now())
 WHERE id = :atkurtas;
SELECT istrinti_naudotoja(:atkurtas);
COMMIT;
