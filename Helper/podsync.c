/*
 * podsync — помічник PodDrop для прямого запису на iPod (через libgpod).
 *
 *   podsync info    MOUNT                → JSON: пристрій, треки, плейлисти
 *   podsync covers  MOUNT OUTDIR [SIZE]  → PNG-обкладинки (одна на зображення), JSON {dbid: файл}
 *   podsync apply   MOUNT PLAN.ini       → додати / змінити / видалити / плейлисти, записати базу
 *   podsync restore MOUNT BACKUPDIR      → повернути базу з копії
 *   podsync orphans MOUNT [--remove]     → файли на iPod, яких немає в базі
 *   podsync init    MOUNT MODEL NAME [GUID] → створити порожній iPod (для тестів)
 *
 * Відповідь завжди одним JSON-об'єктом у stdout: {"ok":true,...} або {"ok":false,"error":"..."}.
 * libgpod — LGPL 2.1, підключається динамічно.
 */
#include <gpod/itdb.h>
#include <glib.h>
#include <glib/gstdio.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#ifdef HAVE_PIXBUF
#include <gdk-pixbuf/gdk-pixbuf.h>
#endif

/* ---------- JSON ---------- */

static void add_error(GString *errors, const char *fmt, ...);

static GString *out;

static void js_str(GString *s, const char *v) {
    g_string_append_c(s, '"');
    if (v) {
        for (const unsigned char *p = (const unsigned char *)v; *p; p++) {
            switch (*p) {
            case '"': g_string_append(s, "\\\""); break;
            case '\\': g_string_append(s, "\\\\"); break;
            case '\n': g_string_append(s, "\\n"); break;
            case '\r': g_string_append(s, "\\r"); break;
            case '\t': g_string_append(s, "\\t"); break;
            default:
                if (*p < 0x20) g_string_append_printf(s, "\\u%04x", *p);
                else g_string_append_c(s, *p);
            }
        }
    }
    g_string_append_c(s, '"');
}

static void kv_str(GString *s, const char *k, const char *v, gboolean comma) {
    js_str(s, k); g_string_append_c(s, ':'); js_str(s, v ? v : "");
    if (comma) g_string_append_c(s, ',');
}
static void kv_int(GString *s, const char *k, gint64 v, gboolean comma) {
    js_str(s, k); g_string_append_printf(s, ":%" G_GINT64_FORMAT, v);
    if (comma) g_string_append_c(s, ',');
}

static int fail(const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    gchar *msg = g_strdup_vprintf(fmt, ap);
    va_end(ap);
    GString *s = g_string_new("{\"ok\":false,\"error\":");
    js_str(s, msg);
    g_string_append(s, "}\n");
    fputs(s->str, stdout);
    g_string_free(s, TRUE);
    g_free(msg);
    return 1;
}

static gchar *dbid_str(guint64 v) { return g_strdup_printf("%" G_GUINT64_FORMAT, v); }

static const char *media_name(guint32 m) {
    if (m & ITDB_MEDIATYPE_AUDIOBOOK) return "audiobook";
    if (m & ITDB_MEDIATYPE_PODCAST) return "podcast";
    if (m & ITDB_MEDIATYPE_MUSICVIDEO) return "musicvideo";
    if (m & ITDB_MEDIATYPE_TVSHOW) return "tvshow";
    if (m & ITDB_MEDIATYPE_MOVIE) return "movie";
    return "audio";
}

static guint32 media_value(const char *n) {
    if (!n) return ITDB_MEDIATYPE_AUDIO;
    if (!strcmp(n, "audiobook")) return ITDB_MEDIATYPE_AUDIOBOOK;
    if (!strcmp(n, "podcast")) return ITDB_MEDIATYPE_PODCAST;
    if (!strcmp(n, "musicvideo")) return ITDB_MEDIATYPE_MUSICVIDEO;
    if (!strcmp(n, "tvshow")) return ITDB_MEDIATYPE_TVSHOW;
    if (!strcmp(n, "movie")) return ITDB_MEDIATYPE_MOVIE;
    return ITDB_MEDIATYPE_AUDIO;
}

static const char *checksum_name(const Itdb_IpodInfo *info) {
    if (!info) return "unknown";
    switch (info->ipod_generation) {
    case ITDB_IPOD_GENERATION_CLASSIC_1:
    case ITDB_IPOD_GENERATION_CLASSIC_2:
    case ITDB_IPOD_GENERATION_CLASSIC_3:
    case ITDB_IPOD_GENERATION_NANO_3:
    case ITDB_IPOD_GENERATION_NANO_4:
        return "hash58";
    case ITDB_IPOD_GENERATION_NANO_5:
        return "hash72";
    case ITDB_IPOD_GENERATION_UNKNOWN:
        return "unknown";
    default:
        return "none";
    }
}

static Itdb_iTunesDB *open_db(const char *mp) {
    GError *err = NULL;
    Itdb_iTunesDB *db = itdb_parse(mp, &err);
    if (!db) {
        fail("Не вдалося прочитати базу iPod: %s", err ? err->message : "невідома помилка");
        if (err) g_error_free(err);
    }
    return db;
}

static Itdb_Track *track_by_dbid(Itdb_iTunesDB *db, guint64 dbid) {
    for (GList *l = db->tracks; l; l = l->next) {
        Itdb_Track *t = l->data;
        if (t->dbid == dbid) return t;
    }
    return NULL;
}

/* ---------- info ---------- */

static void device_json(GString *s, Itdb_iTunesDB *db, const char *mp) {
    const Itdb_IpodInfo *info = itdb_device_get_ipod_info(db->device);
    gchar *guid = itdb_device_get_sysinfo(db->device, "FirewireGuid");
    gchar *model = itdb_device_get_sysinfo(db->device, "ModelNumStr");
    g_string_append(s, "\"device\":{");
    kv_str(s, "modelNumber", info && info->model_number ? info->model_number : (model ? model : ""), TRUE);
    kv_str(s, "model", info ? itdb_info_get_ipod_model_name_string(info->ipod_model) : "", TRUE);
    kv_str(s, "generation", info ? itdb_info_get_ipod_generation_string(info->ipod_generation) : "", TRUE);
    kv_int(s, "capacityGB", info ? (gint64)info->capacity : 0, TRUE);
    kv_str(s, "checksum", checksum_name(info), TRUE);
    kv_str(s, "firewireGuid", guid ? guid : "", TRUE);
    js_str(s, "artwork"); g_string_append(s, itdb_device_supports_artwork(db->device) ? ":true" : ":false");
    g_string_append_c(s, '}');
    g_free(guid); g_free(model);
    (void)mp;
}

static void track_json(GString *s, Itdb_Track *t) {
    gchar *id = dbid_str(t->dbid);
    g_string_append_c(s, '{');
    kv_str(s, "dbid", id, TRUE);
    kv_str(s, "title", t->title, TRUE);
    kv_str(s, "artist", t->artist, TRUE);
    kv_str(s, "album", t->album, TRUE);
    kv_str(s, "albumArtist", t->albumartist, TRUE);
    kv_str(s, "genre", t->genre, TRUE);
    kv_str(s, "composer", t->composer, TRUE);
    kv_str(s, "comment", t->comment, TRUE);
    kv_str(s, "description", t->description, TRUE);
    kv_str(s, "filetype", t->filetype, TRUE);
    kv_str(s, "path", t->ipod_path, TRUE);
    kv_str(s, "media", media_name(t->mediatype), TRUE);
    kv_str(s, "tvShow", t->tvshow, TRUE);
    kv_str(s, "tvEpisode", t->tvepisode, TRUE);
    kv_int(s, "season", t->season_nr, TRUE);
    kv_int(s, "episode", t->episode_nr, TRUE);
    kv_int(s, "timeAdded", (gint64)t->time_added, TRUE);
    kv_int(s, "year", t->year, TRUE);
    kv_int(s, "track", t->track_nr, TRUE);
    kv_int(s, "trackCount", t->tracks, TRUE);
    kv_int(s, "disc", t->cd_nr, TRUE);
    kv_int(s, "discCount", t->cds, TRUE);
    kv_int(s, "compilation", t->compilation, TRUE);
    kv_int(s, "lengthMs", t->tracklen, TRUE);
    kv_int(s, "size", t->size, TRUE);
    kv_int(s, "bitrate", t->bitrate, TRUE);
    kv_int(s, "samplerate", t->samplerate, TRUE);
    kv_int(s, "gapless", t->gapless_track_flag, TRUE);
    kv_int(s, "remember", t->remember_playback_position, TRUE);
    kv_int(s, "artworkID", t->mhii_link, TRUE);
    kv_int(s, "lyrics", t->lyrics_flag, TRUE);
    kv_int(s, "released", (gint64)t->time_released, TRUE);
    kv_int(s, "hasArtwork", t->has_artwork == 0x01 ? 1 : 0, FALSE);
    g_string_append_c(s, '}');
    g_free(id);
}

static int cmd_info(const char *mp) {
    Itdb_iTunesDB *db = open_db(mp);
    if (!db) return 1;
    GString *s = out;
    g_string_append(s, "{\"ok\":true,");
    device_json(s, db, mp);
    g_string_append(s, ",\"tracks\":[");
    gboolean first = TRUE;
    for (GList *l = db->tracks; l; l = l->next) {
        if (!first) g_string_append_c(s, ',');
        first = FALSE;
        track_json(s, l->data);
    }
    g_string_append(s, "],\"playlists\":[");
    first = TRUE;
    for (GList *l = db->playlists; l; l = l->next) {
        Itdb_Playlist *pl = l->data;
        if (!first) g_string_append_c(s, ',');
        first = FALSE;
        g_string_append_c(s, '{');
        kv_str(s, "name", pl->name, TRUE);
        kv_int(s, "master", itdb_playlist_is_mpl(pl), TRUE);
        kv_int(s, "podcasts", itdb_playlist_is_podcasts(pl), TRUE);
        kv_int(s, "smart", pl->is_spl, TRUE);
        g_string_append(s, "\"tracks\":[");
        if (!itdb_playlist_is_mpl(pl)) {
            gboolean f2 = TRUE;
            for (GList *m = pl->members; m; m = m->next) {
                Itdb_Track *t = m->data;
                gchar *id = dbid_str(t->dbid);
                if (!f2) g_string_append_c(s, ',');
                f2 = FALSE;
                js_str(s, id);
                g_free(id);
            }
        }
        g_string_append(s, "]}");
    }
    g_string_append(s, "]}\n");
    itdb_free(db);
    return 0;
}

/* ---------- covers ---------- */

static int cmd_covers(const char *mp, const char *dir, int size) {
#ifdef HAVE_PIXBUF
    Itdb_iTunesDB *db = open_db(mp);
    if (!db) return 1;
    g_mkdir_with_parents(dir, 0755);
    GHashTable *done = g_hash_table_new(g_direct_hash, g_direct_equal);
    GString *s = out;
    g_string_append(s, "{\"ok\":true,\"covers\":{");
    gboolean first = TRUE;
    for (GList *l = db->tracks; l; l = l->next) {
        Itdb_Track *t = l->data;
        if (!itdb_track_has_thumbnails(t)) continue;
        gpointer key = GUINT_TO_POINTER(t->mhii_link ? t->mhii_link : (guint)(t->dbid & 0xffffffff));
        gpointer prev = g_hash_table_lookup(done, key);
        gchar *id = dbid_str(t->dbid);
        if (prev) {
            if (!first) g_string_append_c(s, ',');
            first = FALSE;
            kv_str(s, id, prev, FALSE);
            g_free(id);
            continue;
        }
        GdkPixbuf *pb = itdb_track_get_thumbnail(t, size, size);
        if (!pb) { g_free(id); continue; }
        /* Сирі пікселі RGBA без стиснення: PodDrop сам робить з них картинку. */
        GdkPixbuf *rgba = gdk_pixbuf_get_has_alpha(pb) ? g_object_ref(pb) : gdk_pixbuf_add_alpha(pb, FALSE, 0, 0, 0);
        int w = gdk_pixbuf_get_width(rgba), h = gdk_pixbuf_get_height(rgba), rs = gdk_pixbuf_get_rowstride(rgba);
        GString *px = g_string_sized_new((gsize)w * h * 4);
        const guchar *src = gdk_pixbuf_get_pixels(rgba);
        for (int y = 0; y < h; y++) g_string_append_len(px, (const gchar *)(src + (gsize)y * rs), (gssize)w * 4);
        gchar *name = g_strdup_printf("%s_%dx%d.rgba", id, w, h);
        gchar *path = g_build_filename(dir, name, NULL);
        if (g_file_set_contents(path, px->str, px->len, NULL)) {
            g_hash_table_insert(done, key, g_strdup(name));
            if (!first) g_string_append_c(s, ',');
            first = FALSE;
            kv_str(s, id, name, FALSE);
        }
        g_string_free(px, TRUE);
        g_object_unref(rgba);
        g_object_unref(pb);
        g_free(path); g_free(name); g_free(id);
    }
    g_string_append(s, "}}\n");
    g_hash_table_destroy(done);
    itdb_free(db);
    return 0;
#else
    (void)mp; (void)dir; (void)size;
    return fail("Обкладинки не підтримуються в цій збірці.");
#endif
}

/* ---------- backup / restore ---------- */

static gboolean copy_file(const char *from, const char *to) {
    gchar *data = NULL; gsize len = 0;
    if (!g_file_get_contents(from, &data, &len, NULL)) return FALSE;
    gboolean ok = g_file_set_contents(to, data, len, NULL);
    g_free(data);
    return ok;
}

static gboolean copy_dir_files(const char *from, const char *to) {
    GDir *d = g_dir_open(from, 0, NULL);
    if (!d) return TRUE; /* немає — нема що копіювати */
    g_mkdir_with_parents(to, 0755);
    const char *n;
    gboolean ok = TRUE;
    while ((n = g_dir_read_name(d))) {
        gchar *a = g_build_filename(from, n, NULL);
        gchar *b = g_build_filename(to, n, NULL);
        if (g_file_test(a, G_FILE_TEST_IS_REGULAR)) ok = copy_file(a, b) && ok;
        g_free(a); g_free(b);
    }
    g_dir_close(d);
    return ok;
}

static gboolean backup(const char *mp, const char *dir) {
    gchar *itunes = itdb_get_itunes_dir(mp);
    gchar *art = itdb_get_artwork_dir(mp);
    gchar *bi = g_build_filename(dir, "iTunes", NULL);
    gchar *ba = g_build_filename(dir, "Artwork", NULL);
    gboolean ok = itunes && copy_dir_files(itunes, bi);
    if (ok && art) ok = copy_dir_files(art, ba);
    g_free(itunes); g_free(art); g_free(bi); g_free(ba);
    return ok;
}

static int cmd_restore(const char *mp, const char *dir) {
    gchar *bi = g_build_filename(dir, "iTunes", NULL);
    gchar *ba = g_build_filename(dir, "Artwork", NULL);
    gchar *bdb = g_build_filename(bi, "iTunesDB", NULL);
    if (!g_file_test(bdb, G_FILE_TEST_EXISTS)) {
        g_free(bi); g_free(ba); g_free(bdb);
        return fail("У копії немає бази iTunesDB.");
    }
    gchar *itunes = itdb_get_itunes_dir(mp);
    gchar *control = itdb_get_control_dir(mp);
    gchar *art = itdb_get_artwork_dir(mp);
    if (!art && control) { art = g_build_filename(control, "Artwork", NULL); }
    gboolean ok = itunes && copy_dir_files(bi, itunes);
    if (ok && art && g_file_test(ba, G_FILE_TEST_IS_DIR)) ok = copy_dir_files(ba, art);
    g_free(bi); g_free(ba); g_free(bdb); g_free(itunes); g_free(control); g_free(art);
    if (!ok) return fail("Не вдалося повернути копію бази.");
    g_string_append(out, "{\"ok\":true}\n");
    return 0;
}

/* ---------- apply ---------- */

static gchar *kf_get(GKeyFile *kf, const char *g, const char *k) {
    if (!g_key_file_has_key(kf, g, k, NULL)) return NULL;
    return g_key_file_get_string(kf, g, k, NULL);
}
static gboolean kf_has(GKeyFile *kf, const char *g, const char *k) { return g_key_file_has_key(kf, g, k, NULL); }
static gint64 kf_int(GKeyFile *kf, const char *g, const char *k, gint64 dflt) {
    gchar *v = kf_get(kf, g, k);
    if (!v) return dflt;
    gint64 r = g_ascii_strtoll(v, NULL, 10);
    g_free(v);
    return r;
}

static void set_str(gchar **field, GKeyFile *kf, const char *g, const char *k) {
    if (!kf_has(kf, g, k)) return;
    gchar *v = kf_get(kf, g, k);
    g_free(*field);
    *field = (v && *v) ? v : NULL;
    if (v && !*v) g_free(v);
}

/* Поля, спільні для додавання й зміни. */
static void apply_fields(Itdb_Track *t, GKeyFile *kf, const char *g) {
    if (g_key_file_has_key(kf, g, "lyricsFlag", NULL)) t->lyrics_flag = (guint8)kf_int(kf, g, "lyricsFlag", 0);
    if (g_key_file_has_key(kf, g, "released", NULL)) t->time_released = (time_t)kf_int(kf, g, "released", 0);
    if (g_key_file_has_key(kf, g, "fileSize", NULL)) t->size = (guint32)kf_int(kf, g, "fileSize", t->size);
    set_str(&t->title, kf, g, "title");
    set_str(&t->artist, kf, g, "artist");
    set_str(&t->album, kf, g, "album");
    set_str(&t->albumartist, kf, g, "albumArtist");
    set_str(&t->genre, kf, g, "genre");
    set_str(&t->composer, kf, g, "composer");
    set_str(&t->comment, kf, g, "comment");
    set_str(&t->description, kf, g, "description");
    set_str(&t->grouping, kf, g, "grouping");
    set_str(&t->sort_artist, kf, g, "sortArtist");
    set_str(&t->sort_albumartist, kf, g, "sortAlbumArtist");
    set_str(&t->sort_album, kf, g, "sortAlbum");
    set_str(&t->sort_title, kf, g, "sortTitle");
    set_str(&t->tvshow, kf, g, "tvShow");
    set_str(&t->tvepisode, kf, g, "tvEpisode");
    if (kf_has(kf, g, "season")) t->season_nr = (guint32)kf_int(kf, g, "season", 0);
    if (kf_has(kf, g, "episode")) t->episode_nr = (guint32)kf_int(kf, g, "episode", 0);
    if (kf_has(kf, g, "year")) t->year = (gint32)kf_int(kf, g, "year", 0);
    if (kf_has(kf, g, "track")) t->track_nr = (gint32)kf_int(kf, g, "track", 0);
    if (kf_has(kf, g, "trackCount")) t->tracks = (gint32)kf_int(kf, g, "trackCount", 0);
    if (kf_has(kf, g, "disc")) t->cd_nr = (gint32)kf_int(kf, g, "disc", 0);
    if (kf_has(kf, g, "discCount")) t->cds = (gint32)kf_int(kf, g, "discCount", 0);
    if (kf_has(kf, g, "compilation")) t->compilation = kf_int(kf, g, "compilation", 0) ? 1 : 0;
    if (kf_has(kf, g, "media")) {
        gchar *m = kf_get(kf, g, "media");
        t->mediatype = media_value(m);
        g_free(m);
    }
    if (kf_has(kf, g, "remember")) {
        gboolean r = kf_int(kf, g, "remember", 0) != 0;
        t->remember_playback_position = r ? 1 : 0;
        t->skip_when_shuffling = r ? 1 : 0;
    }
    if (kf_has(kf, g, "gapless")) {
        t->gapless_track_flag = kf_int(kf, g, "gapless", 0) ? 1 : 0;
        t->gapless_album_flag = t->gapless_track_flag;
    }
    t->time_modified = time(NULL);
}

static gboolean set_artwork(Itdb_Track *t, GKeyFile *kf, const char *g, GString *errors) {
    if (kf_has(kf, g, "artworkRemove") && kf_int(kf, g, "artworkRemove", 0)) {
        itdb_track_remove_thumbnails(t);
    }
#ifdef HAVE_PIXBUF
    /* Сирі пікселі RGB (8 біт, 3 канали): не потребують модулів gdk-pixbuf для JPEG/PNG. */
    gchar *raw = kf_get(kf, g, "artworkRGB");
    if (raw && *raw) {
        gint w = (gint)kf_int(kf, g, "artworkWidth", 0), h = (gint)kf_int(kf, g, "artworkHeight", 0);
        gchar *data = NULL; gsize len = 0;
        gboolean ok = FALSE;
        if (w > 0 && h > 0 && g_file_get_contents(raw, &data, &len, NULL) && len == (gsize)w * h * 3) {
            GdkPixbuf *pb = gdk_pixbuf_new_from_data((guchar *)data, GDK_COLORSPACE_RGB, FALSE, 8, w, h, w * 3,
                                                     (GdkPixbufDestroyNotify)g_free, NULL);
            if (pb) {
                ok = itdb_track_set_thumbnails_from_pixbuf(t, pb);
                g_object_unref(pb);
            }
        } else {
            g_free(data);
        }
        if (!ok) add_error(errors, "Обкладинку не прийнято (%dx%d): %s", w, h, raw);
        g_free(raw);
        return ok;
    }
    g_free(raw);
#endif
    gchar *art = kf_get(kf, g, "artwork");
    if (!art || !*art) { g_free(art); return TRUE; }
    gboolean ok = itdb_track_set_thumbnails(t, art);
    if (!ok) {
        if (errors->len > 1) g_string_append_c(errors, ',');
        gchar *m = g_strdup_printf("Обкладинку не прийнято: %s", art);
        js_str(errors, m);
        g_free(m);
    }
    g_free(art);
    return ok;
}

static void add_error(GString *errors, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    gchar *m = g_strdup_vprintf(fmt, ap);
    va_end(ap);
    if (errors->len > 1) g_string_append_c(errors, ',');
    js_str(errors, m);
    g_free(m);
}

static void remove_track_everywhere(Itdb_iTunesDB *db, Itdb_Track *t, gboolean removeFile) {
    for (GList *l = db->playlists; l; l = l->next) {
        Itdb_Playlist *pl = l->data;
        while (itdb_playlist_contains_track(pl, t)) itdb_playlist_remove_track(pl, t);
    }
    if (removeFile) {
        gchar *path = itdb_filename_on_ipod(t);
        if (path) { g_unlink(path); g_free(path); }
    }
    itdb_track_remove(t);
}

static int cmd_apply(const char *mp, const char *planPath) {
    GKeyFile *kf = g_key_file_new();
    GError *err = NULL;
    if (!g_key_file_load_from_file(kf, planPath, G_KEY_FILE_NONE, &err)) {
        int r = fail("Не вдалося прочитати план: %s", err->message);
        g_error_free(err);
        return r;
    }
    Itdb_iTunesDB *db = open_db(mp);
    if (!db) return 1;

    const Itdb_IpodInfo *info = itdb_device_get_ipod_info(db->device);
    const char *cs = checksum_name(info);
    gchar *guid = itdb_device_get_sysinfo(db->device, "FirewireGuid");
    if (!strcmp(cs, "unknown")) {
        g_free(guid); itdb_free(db);
        return fail("Модель iPod невідома (немає ModelNumStr у SysInfo). Без неї iPod не прийме базу.");
    }
    if (!strcmp(cs, "hash58") && (!guid || !*guid)) {
        g_free(guid); itdb_free(db);
        return fail("Немає ідентифікатора iPod (FirewireGuid). Без нього iPod не прийме базу.");
    }
    if (!strcmp(cs, "hash72")) {
        g_free(guid); itdb_free(db);
        return fail("Цей iPod (nano 5) потребує іншого підпису бази, він не підтримується.");
    }
    g_free(guid);

    /* Копія бази перед будь-якою зміною. */
    gchar *bdir = kf_get(kf, "plan", "backup");
    if (bdir && *bdir) {
        if (!backup(mp, bdir)) {
            g_free(bdir); itdb_free(db);
            return fail("Не вдалося зробити копію бази iPod, нічого не змінено.");
        }
    }

    Itdb_Playlist *mpl = itdb_playlist_mpl(db);
    GString *errors = g_string_new("[");
    GString *added = g_string_new("{");
    GHashTable *newTracks = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    int nDel = 0, nUpd = 0, nAdd = 0, nPl = 0;

    gsize ng = 0;
    gchar **groups = g_key_file_get_groups(kf, &ng);

    /* 1. Видалення. */
    for (gsize i = 0; i < ng; i++) {
        if (!g_str_has_prefix(groups[i], "delete:")) continue;
        guint64 id = g_ascii_strtoull(groups[i] + 7, NULL, 10);
        Itdb_Track *t = track_by_dbid(db, id);
        if (!t) { add_error(errors, "Трека %s уже немає на iPod.", groups[i] + 7); continue; }
        remove_track_everywhere(db, t, kf_int(kf, groups[i], "removeFile", 1) != 0);
        nDel++;
    }
    /* 2. Зміни. */
    for (gsize i = 0; i < ng; i++) {
        if (!g_str_has_prefix(groups[i], "update:")) continue;
        guint64 id = g_ascii_strtoull(groups[i] + 7, NULL, 10);
        Itdb_Track *t = track_by_dbid(db, id);
        if (!t) { add_error(errors, "Трека %s немає на iPod, зміни пропущено.", groups[i] + 7); continue; }
        apply_fields(t, kf, groups[i]);
        set_artwork(t, kf, groups[i], errors);
        nUpd++;
    }
    /* 3. Нові треки: копіюємо файл і додаємо в базу. */
    for (gsize i = 0; i < ng; i++) {
        if (!g_str_has_prefix(groups[i], "add:")) continue;
        const char *key = groups[i] + 4;
        gchar *file = kf_get(kf, groups[i], "file");
        if (!file || !g_file_test(file, G_FILE_TEST_IS_REGULAR)) {
            add_error(errors, "Файлу немає: %s", file ? file : "?");
            g_free(file);
            continue;
        }
        Itdb_Track *t = itdb_track_new();
        t->mediatype = ITDB_MEDIATYPE_AUDIO;
        apply_fields(t, kf, groups[i]);
        set_str(&t->filetype, kf, groups[i], "filetype");
        t->tracklen = (gint32)kf_int(kf, groups[i], "lengthMs", 0);
        t->bitrate = (gint32)kf_int(kf, groups[i], "bitrate", 0);
        t->samplerate = (guint16)kf_int(kf, groups[i], "samplerate", 44100);
        t->samplecount = (guint64)kf_int(kf, groups[i], "samplecount", 0);
        t->pregap = (guint32)kf_int(kf, groups[i], "pregap", 0);
        t->postgap = (guint32)kf_int(kf, groups[i], "postgap", 0);
        t->time_added = time(NULL);
        if (t->mediatype & (ITDB_MEDIATYPE_MOVIE | ITDB_MEDIATYPE_MUSICVIDEO | ITDB_MEDIATYPE_TVSHOW))
            t->movie_flag = 1;
        struct stat st;
        if (g_stat(file, &st) == 0) t->size = (guint32)st.st_size;
        itdb_track_add(db, t, -1);
        itdb_playlist_add_track(mpl, t, -1);
        if (t->mediatype & ITDB_MEDIATYPE_PODCAST) {
            Itdb_Playlist *pp = itdb_playlist_podcasts(db);
            if (!pp) { pp = itdb_playlist_new("Podcasts", FALSE); itdb_playlist_set_podcasts(pp); itdb_playlist_add(db, pp, -1); }
            itdb_playlist_add_track(pp, t, -1);
            t->mark_unplayed = 0x02;          /* синя крапка «не слухано», як в iTunes */
            t->skip_when_shuffling = 1;
            if (!t->podcasturl) t->podcasturl = g_strdup("");
        }
        if (t->mediatype & ITDB_MEDIATYPE_AUDIOBOOK) t->skip_when_shuffling = 1;
        set_artwork(t, kf, groups[i], errors);
        GError *cerr = NULL;
        if (!itdb_cp_track_to_ipod(t, file, &cerr)) {
            add_error(errors, "Не вдалося скопіювати на iPod «%s»: %s", t->title ? t->title : file,
                      cerr ? cerr->message : "невідома помилка");
            if (cerr) g_error_free(cerr);
            remove_track_everywhere(db, t, FALSE);
            g_free(file);
            continue;
        }
        g_hash_table_insert(newTracks, g_strdup(key), t);
        gchar *id = dbid_str(t->dbid);
        if (added->len > 1) g_string_append_c(added, ',');
        kv_str(added, key, id, FALSE);
        g_free(id);
        g_free(file);
        nAdd++;
    }
    /* 4. Плейлисти: повний бажаний склад. Назва — у ключі name, наявний плейлист шукаємо за match. */
    for (gsize i = 0; i < ng; i++) {
        if (!g_str_has_prefix(groups[i], "playlist:")) continue;
        gchar *name = kf_get(kf, groups[i], "name");
        gchar *match = kf_get(kf, groups[i], "match");
        if (!name || !*name) { g_free(name); g_free(match); continue; }
        Itdb_Playlist *pl = itdb_playlist_by_name(db, (match && *match) ? match : name);
        if (pl && (itdb_playlist_is_mpl(pl) || itdb_playlist_is_podcasts(pl))) { g_free(name); g_free(match); continue; }
        if (kf_int(kf, groups[i], "delete", 0)) {
            if (pl) { itdb_playlist_remove(pl); nPl++; }
            g_free(name); g_free(match);
            continue;
        }
        if (!pl) { pl = itdb_playlist_new(name, FALSE); itdb_playlist_add(db, pl, -1); }
        else if (g_strcmp0(pl->name, name) != 0) { g_free(pl->name); pl->name = g_strdup(name); }
        if (kf_has(kf, groups[i], "items")) {
            /* Очищаємо і заповнюємо в заданому порядку. */
            while (pl->members) itdb_playlist_remove_track(pl, pl->members->data);
            gsize n = 0;
            gchar **items = g_key_file_get_string_list(kf, groups[i], "items", &n, NULL);
            for (gsize k = 0; k < n; k++) {
                Itdb_Track *t = NULL;
                if (g_str_has_prefix(items[k], "add:")) t = g_hash_table_lookup(newTracks, items[k] + 4);
                else t = track_by_dbid(db, g_ascii_strtoull(items[k], NULL, 10));
                if (t) itdb_playlist_add_track(pl, t, -1);
            }
            g_strfreev(items);
        }
        g_free(name); g_free(match);
        nPl++;
    }
    g_strfreev(groups);

    GError *werr = NULL;
    if (!itdb_write(db, &werr)) {
        int r = fail("iPod не прийняв базу: %s", werr ? werr->message : "невідома помилка");
        if (werr) g_error_free(werr);
        itdb_free(db);
        return r;
    }
    g_string_append(errors, "]");
    g_string_append(added, "}");
    g_string_append_printf(out, "{\"ok\":true,\"deleted\":%d,\"updated\":%d,\"addedCount\":%d,\"playlists\":%d,\"added\":%s,\"errors\":%s,",
                           nDel, nUpd, nAdd, nPl, added->str, errors->str);
    kv_str(out, "checksum", cs, TRUE);
    kv_int(out, "tracks", itdb_tracks_number(db), FALSE);
    g_string_append(out, "}\n");
    g_string_free(errors, TRUE);
    g_string_free(added, TRUE);
    g_hash_table_destroy(newTracks);
    g_free(bdir);
    itdb_free(db);
    g_key_file_free(kf);
    return 0;
}

/* ---------- orphans: файли на iPod, яких немає в базі (після обірваного запису) ---------- */

static int cmd_orphans(const char *mp, gboolean removeThem) {
    Itdb_iTunesDB *db = open_db(mp);
    if (!db) return 1;
    GHashTable *known = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    for (GList *l = db->tracks; l; l = l->next) {
        gchar *f = itdb_filename_on_ipod(l->data);
        if (f) g_hash_table_add(known, f);
    }
    gchar *music = itdb_get_music_dir(mp);
    GString *s = out;
    g_string_append(s, "{\"ok\":true,\"files\":[");
    gboolean first = TRUE;
    gint64 total = 0;
    GDir *top = music ? g_dir_open(music, 0, NULL) : NULL;
    const char *fd;
    while (top && (fd = g_dir_read_name(top))) {
        gchar *sub = g_build_filename(music, fd, NULL);
        GDir *d = g_dir_open(sub, 0, NULL);
        const char *fn;
        while (d && (fn = g_dir_read_name(d))) {
            gchar *path = g_build_filename(sub, fn, NULL);
            if (fn[0] != '.' && g_file_test(path, G_FILE_TEST_IS_REGULAR) && !g_hash_table_contains(known, path)) {
                struct stat st;
                gint64 size = g_stat(path, &st) == 0 ? st.st_size : 0;
                total += size;
                if (!first) g_string_append_c(s, ',');
                first = FALSE;
                js_str(s, path);
                if (removeThem) g_unlink(path);
            }
            g_free(path);
        }
        if (d) g_dir_close(d);
        g_free(sub);
    }
    if (top) g_dir_close(top);
    g_string_append_printf(s, "],\"bytes\":%" G_GINT64_FORMAT ",\"removed\":%s}\n", total, removeThem ? "true" : "false");
    g_free(music);
    g_hash_table_destroy(known);
    itdb_free(db);
    return 0;
}

/* ---------- init (для тестів) ---------- */

static int cmd_init(const char *mp, const char *model, const char *name, const char *guid) {
    GError *err = NULL;
    if (guid && *guid) {
        gchar *dev = g_build_filename(mp, "iPod_Control", "Device", NULL);
        g_mkdir_with_parents(dev, 0755);
        gchar *si = g_build_filename(dev, "SysInfo", NULL);
        gchar *txt = g_strdup_printf("ModelNumStr: %s\nFirewireGuid: %s\n", model, guid);
        g_file_set_contents(si, txt, -1, NULL);
        g_free(txt); g_free(si); g_free(dev);
    }
    if (!itdb_init_ipod(mp, model, name, &err)) {
        int r = fail("Не вдалося створити iPod: %s", err ? err->message : "?");
        if (err) g_error_free(err);
        return r;
    }
    g_string_append(out, "{\"ok\":true}\n");
    return 0;
}

int main(int argc, char **argv) {
    out = g_string_new("");
    if (argc < 3) return fail("Використання: podsync info|covers|apply|restore|init MOUNT ...");
    const char *cmd = argv[1], *mp = argv[2];
    int r;
    if (!strcmp(cmd, "info")) r = cmd_info(mp);
    else if (!strcmp(cmd, "covers") && argc >= 4) r = cmd_covers(mp, argv[3], argc >= 5 ? atoi(argv[4]) : 300);
    else if (!strcmp(cmd, "apply") && argc >= 4) r = cmd_apply(mp, argv[3]);
    else if (!strcmp(cmd, "restore") && argc >= 4) r = cmd_restore(mp, argv[3]);
    else if (!strcmp(cmd, "orphans")) r = cmd_orphans(mp, argc >= 4 && !strcmp(argv[3], "--remove"));
    else if (!strcmp(cmd, "init") && argc >= 5) r = cmd_init(mp, argv[3], argv[4], argc >= 6 ? argv[5] : NULL);
    else r = fail("Невідома команда: %s", cmd);
    if (r == 0) fputs(out->str, stdout);
    g_string_free(out, TRUE);
    return r;
}
