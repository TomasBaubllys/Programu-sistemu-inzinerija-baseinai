-- Baseino užsiėmimų valdymo sistema. Fizinė duomenų bazės schema.
-- DBVS: PostgreSQL 16. Sprendimai paaiskinti skyriuje "Duomenu bazes projektas".
--
-- Duomenų bazė kuriama taip:
--   CREATE DATABASE baseinai TEMPLATE template0 ENCODING 'UTF8'
--     LOCALE_PROVIDER icu ICU_LOCALE 'lt-LT' LOCALE 'C.UTF-8';
--   ALTER DATABASE baseinai SET timezone TO 'UTC';
--
-- Pavadinimai: ER esybiu ir atributu pavadinimai be lietuvisku raidziu
-- (pvz., uzsiemimas, vietu_skaicius, el_pastas).
-- Raktai: bigint tapatybės stulpeliai (API int64).
-- Laikas: timestamptz (saugoma UTC), kalendorinės datos: date.

CREATE EXTENSION IF NOT EXISTS btree_gist;

-- =====================================================================
-- P0.1 Naudotojo paskyra
-- =====================================================================

CREATE TABLE naudotojas (
    id                  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    el_pastas           varchar(254) NOT NULL,
    slaptazodzio_hash   varchar(255) NOT NULL,
    vaidmuo             varchar(20)  NOT NULL,
    busena              varchar(10)  NOT NULL DEFAULT 'aktyvi',
    sukurta             timestamptz  NOT NULL DEFAULT now(),
    deaktyvuota         timestamptz,
    nesekmingi_bandymai smallint     NOT NULL DEFAULT 0,
    uzrakinta_iki       timestamptz,
    istrynimo_prasymas  timestamptz,
    CONSTRAINT naudotojas_el_pastas_uk UNIQUE (el_pastas),
    CONSTRAINT naudotojas_el_pastas_ck CHECK (el_pastas = lower(el_pastas)),
    CONSTRAINT naudotojas_vaidmuo_ck
        CHECK (vaidmuo IN ('dalyvis', 'treneris', 'administratorius')),
    CONSTRAINT naudotojas_busena_ck CHECK (busena IN ('aktyvi', 'neaktyvi')),
    CONSTRAINT naudotojas_deaktyvuota_ck
        CHECK ((busena = 'neaktyvi') = (deaktyvuota IS NOT NULL)),
    CONSTRAINT naudotojas_bandymai_ck CHECK (nesekmingi_bandymai >= 0)
);

CREATE TABLE dalyvio_profilis (
    id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    naudotojas_id      bigint NOT NULL REFERENCES naudotojas ON DELETE CASCADE,
    vardas             varchar(100) NOT NULL,
    pavarde            varchar(100) NOT NULL,
    telefonas          varchar(20),
    gimimo_data        date,
    plaukimo_lygis     varchar(100),
    tikslai            varchar(2000),
    pastabos_treneriui varchar(2000),
    CONSTRAINT dalyvio_profilis_naudotojas_uk UNIQUE (naudotojas_id),
    CONSTRAINT dalyvio_profilis_telefonas_ck
        CHECK (telefonas ~ '^\+?[0-9 ]{1,20}$')
);

CREATE TABLE trenerio_profilis (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    naudotojas_id bigint NOT NULL REFERENCES naudotojas ON DELETE CASCADE,
    vardas        varchar(100) NOT NULL,
    pavarde       varchar(100) NOT NULL,
    aprasymas     varchar(2000),
    CONSTRAINT trenerio_profilis_naudotojas_uk UNIQUE (naudotojas_id)
);

-- Prisijungimo sesijos ir zetonai (API skyrius, autentifikacija).
-- Aktyvumo laikas saugomas Redis.
CREATE TABLE prisijungimo_sesija (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    naudotojas_id bigint NOT NULL REFERENCES naudotojas ON DELETE CASCADE,
    sukurta       timestamptz NOT NULL DEFAULT now(),
    baigta        timestamptz,
    priezastis    varchar(30),
    CONSTRAINT prisijungimo_sesija_priezastis_ck CHECK (
        (baigta IS NULL AND priezastis IS NULL) OR
        (baigta IS NOT NULL AND priezastis IN
            ('atsijungta', 'neveiklumas', 'deaktyvuota',
             'slaptazodis_pakeistas', 'zetonas_pakartotas')))
);
CREATE INDEX prisijungimo_sesija_naudotojas_ix
    ON prisijungimo_sesija (naudotojas_id) WHERE baigta IS NULL;

CREATE TABLE atnaujinimo_zetonas (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sesija_id    uuid   NOT NULL REFERENCES prisijungimo_sesija ON DELETE CASCADE,
    zetono_maisa bytea  NOT NULL,
    isduotas     timestamptz NOT NULL DEFAULT now(),
    panaudotas   timestamptz,
    CONSTRAINT atnaujinimo_zetonas_maisa_uk UNIQUE (zetono_maisa),
    CONSTRAINT atnaujinimo_zetonas_maisa_ck CHECK (octet_length(zetono_maisa) = 32)
);
CREATE INDEX atnaujinimo_zetonas_sesija_ix ON atnaujinimo_zetonas (sesija_id);

CREATE TABLE slaptazodzio_atkurimas (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    naudotojas_id bigint NOT NULL REFERENCES naudotojas ON DELETE CASCADE,
    zetono_maisa  bytea  NOT NULL,
    sukurta       timestamptz NOT NULL DEFAULT now(),
    galioja_iki   timestamptz NOT NULL,
    panaudota     timestamptz,
    CONSTRAINT slaptazodzio_atkurimas_maisa_uk UNIQUE (zetono_maisa),
    CONSTRAINT slaptazodzio_atkurimas_maisa_ck CHECK (octet_length(zetono_maisa) = 32),
    CONSTRAINT slaptazodzio_atkurimas_galioja_ck
        CHECK (galioja_iki = sukurta + interval '1 hour')
);
CREATE INDEX slaptazodzio_atkurimas_naudotojas_ix
    ON slaptazodzio_atkurimas (naudotojas_id);

-- Administratoriaus veiksmų žurnalas (NFR-05).
CREATE TABLE administratoriaus_zurnalas (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ivyko         timestamptz NOT NULL DEFAULT now(),
    atliko_id     bigint REFERENCES naudotojas ON DELETE SET NULL,
    veiksmas      varchar(30) NOT NULL,
    paveiktas_id  bigint REFERENCES naudotojas ON DELETE SET NULL,
    detales       jsonb,
    CONSTRAINT administratoriaus_zurnalas_veiksmas_ck CHECK (veiksmas IN
        ('user_created', 'user_updated', 'role_changed',
         'user_deactivated', 'user_activated', 'user_erased'))
);
CREATE INDEX administratoriaus_zurnalas_ivyko_ix ON administratoriaus_zurnalas (ivyko);
CREATE INDEX administratoriaus_zurnalas_paveiktas_ix
    ON administratoriaus_zurnalas (paveiktas_id);

-- =====================================================================
-- P0.2 Sporto erdvė, P0.3 Įranga
-- =====================================================================

CREATE TABLE sporto_erdve (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pavadinimas    varchar(100) NOT NULL,
    adresas        varchar(200) NOT NULL,
    vietu_skaicius integer NOT NULL,
    CONSTRAINT sporto_erdve_pavadinimas_uk UNIQUE (pavadinimas),
    CONSTRAINT sporto_erdve_vietos_ck CHECK (vietu_skaicius BETWEEN 1 AND 500)
);

CREATE TABLE erdves_profilis (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    erdve_id     bigint NOT NULL REFERENCES sporto_erdve ON DELETE CASCADE,
    vaizdo_raiska varchar(10) NOT NULL,
    garso_raiska  varchar(10) NOT NULL,
    CONSTRAINT erdves_profilis_erdve_uk UNIQUE (erdve_id),
    CONSTRAINT erdves_profilis_vaizdas_ck CHECK (vaizdo_raiska IN ('1920x1080', '1280x720')),
    CONSTRAINT erdves_profilis_garsas_ck CHECK (garso_raiska IN ('stereo', 'mono'))
);

CREATE TABLE irenginys (
    id                          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    erdve_id                    bigint NOT NULL REFERENCES sporto_erdve,
    tipas                       varchar(20)  NOT NULL,
    pavadinimas                 varchar(100) NOT NULL,
    busena                      varchar(12)  NOT NULL DEFAULT 'naudojamas',
    programines_irangos_versija varchar(50),
    ip_adresas                  inet,
    rakto_maisa                 bytea,
    raktas_isduotas             timestamptz,
    CONSTRAINT irenginys_tipas_ck
        CHECK (tipas IN ('grotuvas', 'ekranas', 'garso_siustuvas', 'kolonele')),
    CONSTRAINT irenginys_busena_ck
        CHECK (busena IN ('naudojamas', 'taisomas', 'grazintas')),
    CONSTRAINT irenginys_raktas_ck CHECK (
        (tipas = 'grotuvas' AND octet_length(rakto_maisa) = 32 AND raktas_isduotas IS NOT NULL)
        OR (tipas <> 'grotuvas' AND rakto_maisa IS NULL AND raktas_isduotas IS NULL)),
    CONSTRAINT irenginys_raktas_uk UNIQUE (rakto_maisa)
);
CREATE INDEX irenginys_erdve_ix ON irenginys (erdve_id);
-- Erdvėje ne daugiau kaip vienas naudojamas grotuvas (NFR-10).
CREATE UNIQUE INDEX irenginys_vienas_grotuvas_uk
    ON irenginys (erdve_id) WHERE tipas = 'grotuvas' AND busena = 'naudojamas';

CREATE TABLE vaizdo_irenginio_nustatymai (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    irenginys_id bigint NOT NULL REFERENCES irenginys ON DELETE CASCADE,
    raiska       varchar(10) NOT NULL,
    ryskumas     smallint    NOT NULL,
    CONSTRAINT vaizdo_nust_irenginys_uk UNIQUE (irenginys_id),
    CONSTRAINT vaizdo_nust_raiska_ck CHECK (raiska IN ('1920x1080', '1280x720')),
    CONSTRAINT vaizdo_nust_ryskumas_ck CHECK (ryskumas BETWEEN 0 AND 100)
);

CREATE TABLE garso_irenginio_nustatymai (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    irenginys_id bigint NOT NULL REFERENCES irenginys ON DELETE CASCADE,
    garsumas     smallint    NOT NULL,
    isejimas     varchar(10) NOT NULL,
    CONSTRAINT garso_nust_irenginys_uk UNIQUE (irenginys_id),
    CONSTRAINT garso_nust_garsumas_ck CHECK (garsumas BETWEEN 0 AND 100),
    CONSTRAINT garso_nust_isejimas_ck
        CHECK (isejimas IN ('hdmi', 'analog', 'bluetooth', 'radio'))
);

-- =====================================================================
-- P1.2 Mokomoji medžiaga, P1.1 Pratimų katalogas
-- =====================================================================

CREATE TABLE mokomoji_medziaga (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pavadinimas   varchar(150) NOT NULL,
    tipas         varchar(10)  NOT NULL,
    failo_nuoroda varchar(300) NOT NULL,
    saltinis      varchar(300) NOT NULL,
    mime_tipas    varchar(50)  NOT NULL,
    trukme_s      integer NOT NULL,
    plotis        integer,
    aukstis       integer,
    dydis_baitais bigint  NOT NULL,
    sha256        bytea   NOT NULL,
    sukurta       timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT medziaga_nuoroda_uk UNIQUE (failo_nuoroda),
    CONSTRAINT medziaga_tipas_ck CHECK (tipas IN ('vaizdas', 'garsas')),
    CONSTRAINT medziaga_mime_ck CHECK (
        (tipas = 'vaizdas' AND mime_tipas = 'video/mp4') OR
        (tipas = 'garsas' AND mime_tipas IN ('audio/mpeg', 'audio/mp4'))),
    CONSTRAINT medziaga_trukme_ck CHECK (trukme_s > 0),
    CONSTRAINT medziaga_matmenys_ck CHECK (
        (tipas = 'vaizdas' AND plotis BETWEEN 1 AND 1920 AND aukstis BETWEEN 1 AND 1080) OR
        (tipas = 'garsas' AND plotis IS NULL AND aukstis IS NULL)),
    CONSTRAINT medziaga_dydis_ck CHECK (dydis_baitais BETWEEN 1 AND 2147483648),
    CONSTRAINT medziaga_sha256_ck CHECK (octet_length(sha256) = 32)
);

CREATE TABLE pratimas (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    medziaga_id   bigint NOT NULL REFERENCES mokomoji_medziaga,
    pavadinimas   varchar(150)  NOT NULL,
    aprasymas     varchar(4000) NOT NULL,
    raumenu_grupe varchar(100)
);
CREATE INDEX pratimas_medziaga_ix ON pratimas (medziaga_id);

-- =====================================================================
-- P1.3 Užsiėmimo programa
-- =====================================================================

CREATE TABLE uzsiemimo_programa (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pavadinimas varchar(150) NOT NULL,
    aprasymas   varchar(4000),
    archyvuota  boolean NOT NULL DEFAULT false,
    sukurta     timestamptz NOT NULL DEFAULT now(),
    atnaujinta  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE programos_versija (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    programa_id bigint NOT NULL REFERENCES uzsiemimo_programa,
    treneris_id bigint REFERENCES trenerio_profilis ON DELETE SET NULL,
    versijos_nr integer NOT NULL,
    sukurta     timestamptz NOT NULL DEFAULT now(),
    busena      varchar(10) NOT NULL DEFAULT 'aktuali',
    CONSTRAINT programos_versija_nr_uk UNIQUE (programa_id, versijos_nr),
    CONSTRAINT programos_versija_nr_ck CHECK (versijos_nr >= 1),
    CONSTRAINT programos_versija_busena_ck CHECK (busena IN ('aktuali', 'ankstesne'))
);
-- Programa turi lygiai vieną aktualią versiją.
CREATE UNIQUE INDEX programos_versija_aktuali_uk
    ON programos_versija (programa_id) WHERE busena = 'aktuali';

CREATE TABLE programos_etapas (
    id                   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    versija_id           bigint NOT NULL REFERENCES programos_versija ON DELETE CASCADE,
    garso_instrukcija_id bigint REFERENCES mokomoji_medziaga,
    eiles_nr             integer NOT NULL,
    trukme_s             integer NOT NULL,
    instrukcija          varchar(2000),
    CONSTRAINT programos_etapas_nr_uk UNIQUE (versija_id, eiles_nr),
    CONSTRAINT programos_etapas_nr_ck CHECK (eiles_nr >= 1),
    CONSTRAINT programos_etapas_trukme_ck CHECK (trukme_s BETWEEN 1 AND 7200)
);
CREATE INDEX programos_etapas_garsas_ix
    ON programos_etapas (garso_instrukcija_id) WHERE garso_instrukcija_id IS NOT NULL;

CREATE TABLE etapo_pratimas (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    etapas_id   bigint NOT NULL REFERENCES programos_etapas ON DELETE CASCADE,
    pratimas_id bigint NOT NULL REFERENCES pratimas,
    eiles_nr    integer NOT NULL,
    CONSTRAINT etapo_pratimas_nr_uk UNIQUE (etapas_id, eiles_nr),
    CONSTRAINT etapo_pratimas_nr_ck CHECK (eiles_nr >= 1)
);
CREATE INDEX etapo_pratimas_pratimas_ix ON etapo_pratimas (pratimas_id);

-- =====================================================================
-- P2.1 Užsiėmimas
-- =====================================================================

CREATE TABLE uzsiemimas (
    id                     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    versija_id             bigint NOT NULL REFERENCES programos_versija,
    erdve_id               bigint NOT NULL REFERENCES sporto_erdve,
    treneris_id            bigint REFERENCES trenerio_profilis ON DELETE SET NULL,
    pavadinimas            varchar(150) NOT NULL,
    tipas                  varchar(12)  NOT NULL,
    rezimas                varchar(12)  NOT NULL,
    vietu_skaicius         integer NOT NULL,
    pradzia                timestamptz NOT NULL,
    trukme_min             integer NOT NULL,
    pabaiga                timestamptz NOT NULL,
    turinys_parengtas      boolean NOT NULL DEFAULT false,
    rysys_atkurtas         boolean NOT NULL DEFAULT false,
    busena                 varchar(20) NOT NULL DEFAULT 'suplanuotas',
    busenos_versija        integer  NOT NULL DEFAULT 0,
    garsumas               smallint NOT NULL DEFAULT 70,
    instrukcijos_nutildytos boolean NOT NULL DEFAULT false,
    paketo_maisa           bytea,
    faktine_pradzia        timestamptz,
    faktine_pabaiga        timestamptz,
    sukurta                timestamptz NOT NULL DEFAULT now(),
    atnaujinta             timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uzsiemimas_tipas_ck CHECK (tipas IN ('individualus', 'grupinis')),
    CONSTRAINT uzsiemimas_rezimas_ck CHECK (rezimas IN ('su_treneriu', 'virtualus')),
    CONSTRAINT uzsiemimas_busena_ck CHECK (busena IN
        ('suplanuotas', 'vykdomas', 'pristabdytas', 'vykdomas_be_rysio',
         'uzbaigtas', 'atsauktas', 'neivykes')),
    CONSTRAINT uzsiemimas_vietos_ck CHECK (vietu_skaicius BETWEEN 1 AND 500),
    CONSTRAINT uzsiemimas_individualus_ck
        CHECK (tipas <> 'individualus' OR vietu_skaicius = 1),
    CONSTRAINT uzsiemimas_trukme_ck CHECK (trukme_min BETWEEN 5 AND 480),
    CONSTRAINT uzsiemimas_pabaiga_ck
        CHECK (pabaiga = pradzia + make_interval(mins => trukme_min)),
    -- Virtualaus trenerio užsiėmimas trenerio neturi. Neužbaigtas užsiėmimas
    -- su treneriu jį turi visada; užbaigtame jis gali būti tuščias tik
    -- ištrynus trenerio paskyrą.
    CONSTRAINT uzsiemimas_treneris_ck CHECK (
        (rezimas = 'virtualus' AND treneris_id IS NULL) OR
        (rezimas = 'su_treneriu' AND (treneris_id IS NOT NULL OR
            busena IN ('uzbaigtas', 'atsauktas', 'neivykes')))),
    CONSTRAINT uzsiemimas_rysys_ck
        CHECK (NOT rysys_atkurtas OR busena = 'vykdomas_be_rysio'),
    CONSTRAINT uzsiemimas_versija_ck CHECK (busenos_versija >= 0),
    CONSTRAINT uzsiemimas_garsumas_ck CHECK (garsumas BETWEEN 0 AND 100),
    CONSTRAINT uzsiemimas_paketas_ck
        CHECK (paketo_maisa IS NULL OR octet_length(paketo_maisa) = 32),
    -- Erdvėje vienu metu vyksta tik vienas užsiėmimas (API N-8).
    CONSTRAINT uzsiemimas_erdve_laikas_ex EXCLUDE USING gist
        (erdve_id WITH =, tstzrange(pradzia, pabaiga) WITH &&)
        WHERE (busena NOT IN ('atsauktas', 'neivykes')),
    -- Treneris vienu metu veda tik vieną užsiėmimą (API COACH_TIME_CONFLICT).
    CONSTRAINT uzsiemimas_treneris_laikas_ex EXCLUDE USING gist
        (treneris_id WITH =, tstzrange(pradzia, pabaiga) WITH &&)
        WHERE (treneris_id IS NOT NULL AND busena NOT IN ('atsauktas', 'neivykes'))
);
CREATE INDEX uzsiemimas_pradzia_ix ON uzsiemimas (pradzia);
CREATE INDEX uzsiemimas_versija_ix ON uzsiemimas (versija_id);
-- Fono darbai J-1 ir J-5 ieško tik suplanuotų užsiėmimų.
CREATE INDEX uzsiemimas_suplanuoti_ix
    ON uzsiemimas (pabaiga) WHERE busena = 'suplanuotas';
-- Fono darbas J-2 stebi tik vykdomus užsiėmimus.
CREATE INDEX uzsiemimas_vykdomi_ix ON uzsiemimas (erdve_id)
    WHERE busena IN ('vykdomas', 'pristabdytas', 'vykdomas_be_rysio');

CREATE TABLE uzsiemimo_nustatymai (
    id                bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    uzsiemimas_id     bigint NOT NULL REFERENCES uzsiemimas ON DELETE CASCADE,
    vaizdo_nustatymai varchar(10) NOT NULL,
    garso_nustatymai  varchar(10) NOT NULL,
    CONSTRAINT uzsiemimo_nust_uzsiemimas_uk UNIQUE (uzsiemimas_id),
    CONSTRAINT uzsiemimo_nust_vaizdas_ck
        CHECK (vaizdo_nustatymai IN ('1920x1080', '1280x720')),
    CONSTRAINT uzsiemimo_nust_garsas_ck CHECK (garso_nustatymai IN ('stereo', 'mono'))
);

CREATE TABLE vykdymo_zurnalas (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    uzsiemimas_id bigint NOT NULL REFERENCES uzsiemimas,
    laikas        timestamptz NOT NULL DEFAULT now(),
    ivykis        varchar(30) NOT NULL,
    etapas_id     bigint REFERENCES programos_etapas,
    treneris_id   bigint REFERENCES trenerio_profilis ON DELETE SET NULL,
    detales       jsonb,
    pranesimo_id  uuid,
    -- connection_lost irasas: detales = {deviceId, stageOrder, restoredAt}.
    -- restoredAt yra vienintelis veliau pildomas zurnalo laukas.
    CONSTRAINT vykdymo_zurnalas_pranesimas_uk UNIQUE (pranesimo_id),
    CONSTRAINT vykdymo_zurnalas_ivykis_ck CHECK (ivykis IN
        ('session_started', 'session_paused', 'session_resumed', 'stage_skipped',
         'stage_jumped', 'duration_adjusted', 'volume_changed',
         'instructions_muted', 'instructions_unmuted', 'session_ended',
         'stage_started', 'stage_ended', 'program_finished',
         'connection_lost', 'connection_restored', 'content_ready',
         'content_invalidated', 'content_not_ready', 'session_not_held')),
    -- Sistemos ir grotuvo įvykiai trenerio neturi.
    CONSTRAINT vykdymo_zurnalas_treneris_ck CHECK (
        treneris_id IS NULL OR ivykis IN
        ('session_started', 'session_paused', 'session_resumed', 'stage_skipped',
         'stage_jumped', 'duration_adjusted', 'volume_changed',
         'instructions_muted', 'instructions_unmuted', 'session_ended'))
);
CREATE INDEX vykdymo_zurnalas_uzsiemimas_ix ON vykdymo_zurnalas (uzsiemimas_id, laikas);
-- Ryšio sutrikimų sąrašas (PA-16).
CREATE INDEX vykdymo_zurnalas_sutrikimai_ix
    ON vykdymo_zurnalas (laikas) WHERE ivykis = 'connection_lost';

-- =====================================================================
-- P3.1 Rezervacija ir lankomumas
-- =====================================================================

CREATE TABLE rezervacija (
    id                    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    uzsiemimas_id         bigint NOT NULL REFERENCES uzsiemimas,
    dalyvis_id            bigint REFERENCES dalyvio_profilis,
    uzregistravo_id       bigint REFERENCES naudotojas ON DELETE SET NULL,
    atsauke_id            bigint REFERENCES naudotojas ON DELETE SET NULL,
    uzregistravo_vaidmuo  varchar(20) NOT NULL,
    atsauke_vaidmuo       varchar(20),
    sukurta               timestamptz NOT NULL DEFAULT now(),
    atsaukta              timestamptz,
    priminimas_issiustas  boolean NOT NULL DEFAULT false,
    busena                varchar(10) NOT NULL DEFAULT 'aktyvi',
    anonimizuota          timestamptz,
    CONSTRAINT rezervacija_busena_ck
        CHECK (busena IN ('aktyvi', 'atsaukta', 'pasalinta', 'uzbaigta')),
    CONSTRAINT rezervacija_atsaukta_ck
        CHECK ((busena IN ('atsaukta', 'pasalinta')) = (atsaukta IS NOT NULL)),
    -- Vaidmuo veiksmo metu; lieka ir anonimizavus (API createdBy, cancelledBy).
    CONSTRAINT rezervacija_vaidmuo_ck CHECK (
        uzregistravo_vaidmuo IN ('dalyvis', 'treneris', 'administratorius') AND
        (atsauke_vaidmuo IN ('dalyvis', 'treneris', 'administratorius')
            OR atsauke_vaidmuo IS NULL) AND
        ((atsaukta IS NULL) = (atsauke_vaidmuo IS NULL))),
    -- Dalyvio nuoroda tuščia tik po anonimizavimo (NFR-08, NFR-42).
    CONSTRAINT rezervacija_dalyvis_ck
        CHECK (dalyvis_id IS NOT NULL OR anonimizuota IS NOT NULL)
);
-- Dalyvis turi ne daugiau kaip vieną aktyvią to paties užsiėmimo rezervaciją.
CREATE UNIQUE INDEX rezervacija_aktyvi_uk
    ON rezervacija (uzsiemimas_id, dalyvis_id) WHERE busena = 'aktyvi';
CREATE INDEX rezervacija_uzsiemimas_ix ON rezervacija (uzsiemimas_id, busena);
CREATE INDEX rezervacija_dalyvis_ix ON rezervacija (dalyvis_id, sukurta);

CREATE TABLE lankomumo_irasas (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    rezervacija_id bigint  NOT NULL REFERENCES rezervacija,
    dalyvavo       boolean NOT NULL,
    pazymejo_id    bigint REFERENCES trenerio_profilis ON DELETE SET NULL,
    pazymeta       timestamptz NOT NULL DEFAULT now(),
    pataisyta      timestamptz,
    CONSTRAINT lankomumo_irasas_rezervacija_uk UNIQUE (rezervacija_id),
    CONSTRAINT lankomumo_irasas_pataisyta_ck CHECK (pataisyta >= pazymeta)
);

-- =====================================================================
-- P4.1 Asmeninė programa
-- =====================================================================

CREATE TABLE ivertinimas (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    dalyvis_id  bigint NOT NULL REFERENCES dalyvio_profilis ON DELETE CASCADE,
    treneris_id bigint REFERENCES trenerio_profilis ON DELETE SET NULL,
    data        date NOT NULL,
    isvados     varchar(4000),
    sukurta     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ivertinimas_dalyvis_ix ON ivertinimas (dalyvis_id);
CREATE INDEX ivertinimas_treneris_ix ON ivertinimas (treneris_id);

CREATE TABLE asmenine_programa (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    dalyvis_id     bigint NOT NULL REFERENCES dalyvio_profilis ON DELETE CASCADE,
    treneris_id    bigint REFERENCES trenerio_profilis ON DELETE SET NULL,
    ivertinimas_id bigint NOT NULL REFERENCES ivertinimas,
    pavadinimas    varchar(150) NOT NULL,
    aprasymas      varchar(4000),
    busena         varchar(12) NOT NULL DEFAULT 'galiojanti',
    sukurta        timestamptz NOT NULL DEFAULT now(),
    atnaujinta     timestamptz NOT NULL DEFAULT now(),
    uzdaryta       timestamptz,
    CONSTRAINT asmenine_programa_ivertinimas_uk UNIQUE (ivertinimas_id),
    CONSTRAINT asmenine_programa_busena_ck
        CHECK (busena IN ('galiojanti', 'uzbaigta', 'archyvuota')),
    CONSTRAINT asmenine_programa_uzdaryta_ck
        CHECK ((busena = 'galiojanti') = (uzdaryta IS NULL))
);
CREATE INDEX asmenine_programa_dalyvis_ix ON asmenine_programa (dalyvis_id);
CREATE INDEX asmenine_programa_treneris_ix ON asmenine_programa (treneris_id);
CREATE INDEX asmenine_programa_uzdaryta_ix
    ON asmenine_programa (uzdaryta) WHERE uzdaryta IS NOT NULL;

CREATE TABLE programos_pratimas (
    id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    asm_programa_id bigint NOT NULL REFERENCES asmenine_programa ON DELETE CASCADE,
    pratimas_id     bigint NOT NULL REFERENCES pratimas,
    eiles_nr        integer NOT NULL,
    serijos         smallint,
    pakartojimai    smallint,
    CONSTRAINT programos_pratimas_nr_uk UNIQUE (asm_programa_id, eiles_nr),
    CONSTRAINT programos_pratimas_nr_ck CHECK (eiles_nr >= 1),
    CONSTRAINT programos_pratimas_serijos_ck CHECK (serijos BETWEEN 1 AND 100),
    CONSTRAINT programos_pratimas_pakart_ck CHECK (pakartojimai BETWEEN 1 AND 1000)
);
CREATE INDEX programos_pratimas_pratimas_ix ON programos_pratimas (pratimas_id);

CREATE TABLE pasiruosimo_rekomendacija (
    id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    asm_programa_id bigint NOT NULL REFERENCES asmenine_programa ON DELETE CASCADE,
    tekstas         varchar(2000) NOT NULL
);
CREATE INDEX pasiruosimo_rekomendacija_programa_ix
    ON pasiruosimo_rekomendacija (asm_programa_id);

CREATE TABLE namu_uzduotis (
    id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    asm_programa_id bigint NOT NULL REFERENCES asmenine_programa ON DELETE CASCADE,
    pratimas_id     bigint NOT NULL REFERENCES pratimas,
    terminas        date NOT NULL
);
CREATE INDEX namu_uzduotis_programa_ix ON namu_uzduotis (asm_programa_id);
CREATE INDEX namu_uzduotis_pratimas_ix ON namu_uzduotis (pratimas_id);

-- =====================================================================
-- Laiškų eilė (API skyrius, fono darbai J-3 ir J-4)
-- =====================================================================

CREATE TABLE laisku_eile (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    unikalumo_raktas varchar(200) NOT NULL,
    laiskas          varchar(3)   NOT NULL,
    naudotojas_id    bigint NOT NULL REFERENCES naudotojas ON DELETE CASCADE,
    duomenys         jsonb  NOT NULL,
    busena           varchar(10) NOT NULL DEFAULT 'laukia',
    bandymai         smallint NOT NULL DEFAULT 0,
    kitas_bandymas   timestamptz NOT NULL DEFAULT now(),
    sukurta          timestamptz NOT NULL DEFAULT now(),
    issiusta         timestamptz,
    CONSTRAINT laisku_eile_raktas_uk UNIQUE (unikalumo_raktas),
    CONSTRAINT laisku_eile_laiskas_ck CHECK (laiskas IN ('L-1', 'L-2', 'L-3', 'L-4', 'L-5')),
    CONSTRAINT laisku_eile_busena_ck CHECK (busena IN ('laukia', 'issiustas', 'nepavyko')),
    CONSTRAINT laisku_eile_bandymai_ck CHECK (bandymai BETWEEN 0 AND 4),
    CONSTRAINT laisku_eile_issiusta_ck
        CHECK ((busena = 'issiustas') = (issiusta IS NOT NULL))
);
CREATE INDEX laisku_eile_laukia_ix ON laisku_eile (kitas_bandymas) WHERE busena = 'laukia';
CREATE INDEX laisku_eile_naudotojas_ix ON laisku_eile (naudotojas_id);

-- =====================================================================
-- Naudotojo duomenų ištrynimas ir anonimizavimas (NFR-05, NFR-07, NFR-08)
-- =====================================================================
-- Viena transakcija. Kviečia J-6 (praėjus 3 mėn. po deaktyvavimo) ir
-- administratoriaus ištrynimo operacija (dalyvio prašymas).
-- Paskyra prieš tai turi būti deaktyvuota.

CREATE FUNCTION istrinti_naudotoja(p_naudotojas_id bigint)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    v_dalyvis  bigint;
    v_treneris bigint;
BEGIN
    PERFORM 1 FROM naudotojas
     WHERE id = p_naudotojas_id AND busena = 'neaktyvi' FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Paskyra % nerasta arba neišjungta', p_naudotojas_id;
    END IF;

    SELECT id INTO v_dalyvis  FROM dalyvio_profilis  WHERE naudotojas_id = p_naudotojas_id;
    SELECT id INTO v_treneris FROM trenerio_profilis WHERE naudotojas_id = p_naudotojas_id;

    -- Rezervacijos ir lankomumas lieka, bet nebesusiejami su asmeniu.
    UPDATE rezervacija
       SET dalyvis_id = NULL, anonimizuota = now()
     WHERE dalyvis_id = v_dalyvis;

    -- Administratoriaus žurnale lieka veiksmo tipas ir laikas.
    UPDATE administratoriaus_zurnalas
       SET detales = NULL
     WHERE paveiktas_id = p_naudotojas_id;

    -- Kitos nuorodos (užregistravo, atšaukė, pažymėjo, versijos autorius,
    -- treneris vykdymo žurnale ir asmeninėse programose) išvalomos per
    -- ON DELETE SET NULL. Asmeninės programos ir įvertinimai ištrinami per
    -- ON DELETE CASCADE kartu su dalyvio profiliu.
    DELETE FROM dalyvio_profilis  WHERE id = v_dalyvis;
    DELETE FROM trenerio_profilis WHERE id = v_treneris;
    DELETE FROM naudotojas        WHERE id = p_naudotojas_id;
END;
$$;
