#!/bin/bash
# Purge engine: drives the unmodified Mole core for the Mac app.
#
#   purge-engine.sh <command> <preview|live> <request-file>
#
# Contract
# - Records go to stdout as: type NUL count NUL field... NUL. Everything Mole
#   prints goes to stderr. A run counts only if it ends with "end ok" and exit 0.
# - Nothing is removed unless the mode is exactly "live" AND the exact path is in
#   the request AND it is still the same file as in the preview AND Mole's own
#   fresh scan still offers it AND Mole's own guards at the sink still agree.
# - The only deletion command in this file clears its own request folder. Every
#   removal of user data goes through
#   safe_remove or mole_delete in lib/core/file_ops.sh.
# - Mole's real "clean" mode is never used: it would run owner commands and
#   remove things that never had a preview row. The scan always stays a dry run,
#   and one approved item is removed at the point where Mole records it, because
#   many guards only exist in the scope of the recording function.
set -euo pipefail
exec 9>&1 1>&2 # not fd 3: lib/core/timeout.sh uses it

PE_NL=$'\n'
pe_emit() {
    local pe_type="$1"
    shift
    if [[ $# -eq 0 ]]; then printf '%s\0000\0' "$pe_type" >&9; else printf '%s\0' "$pe_type" "$#" "$@" >&9; fi
}
pe_die() {
    pe_emit end fail "$1"
    trap - EXIT
    exit 70
}

PE_CMD="${1:-}"
PE_MODE="${2:-}"
PE_REQUEST="${3:-}"
[[ $EUID -ne 0 ]] || pe_die "Purge läuft nicht als root."
[[ "$PE_MODE" == preview || "$PE_MODE" == live ]] || pe_die "Unbekannte Betriebsart."
[[ -n "${HOME:-}" && "$HOME" == /* && -d "$HOME" ]] || pe_die "Benutzerordner nicht gefunden."
PE_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PE_ROOT="$(cd "$PE_HERE/../.." && pwd -P)"
set -- # sourced files must not see our arguments

# The app already starts us with a fixed environment. This is the second lock.
unset MOLE_PURGE_YES MOLE_TEST_MODE MOLE_UNINSTALL_MODE MOLE_HAS_FDA MOLE_SKIP_MAIN BASH_ENV \
    SUDO_USER SUDO_UID SUDO_GID MO_NO_OPLOG MOLE_DELETE_LOG MOLE_USER_HOME MO_DEBUG \
    _MOLE_DEFER_CONTAINER_HANDLE_PROBE _MOLE_DRY_RUN_TARGET_PREVALIDATED MOLE_DELETE_MODE
export PATH="$PE_HERE/shims:$PATH" HOMEBREW_NO_AUTO_UPDATE=1
[[ "$(command -v sudo)" == "$PE_HERE/shims/sudo" ]] || pe_die "Die Sperre für Administratorrechte fehlt."

# Removal commands honour the mode; every other command is a dry run.
case "$PE_CMD" in
    remove-* | uninstall | trash | trash-found) PE_ACT=true ;;
    *)
        PE_ACT=false
        PE_MODE=preview
        ;;
esac
export MOLE_DRY_RUN=1
# clean and the trash can stay dry runs even when live, see the contract above.
case "$PE_CMD" in
    remove-clean | remove-trashcan) ;;
    *) [[ "$PE_MODE" == live ]] && export MOLE_DRY_RUN=0 ;;
esac

PE_TMP="$(dirname "$PE_REQUEST")"
[[ -f "$PE_REQUEST" && ! -L "$PE_REQUEST" && -O "$PE_TMP" ]] || pe_die "Die Anfrage fehlt."
PE_DONE="$PE_TMP/done"       # NUL paths that already have a result
PE_REMOVED="$PE_TMP/removed" # one size in KB per removed item
# Mole reads its lists through here-strings. Without room for bash's temp files
# (full disk) they come out empty and every search would look "clean".
pe_probe=""
IFS= read -r pe_probe 2> /dev/null <<< ok || true
[[ "$pe_probe" == ok ]] && printf ok 2> /dev/null > "$PE_TMP/probe" && [[ -s "$PE_TMP/probe" ]] ||
    pe_die "Es lassen sich keine Zwischendateien anlegen. Vermutlich ist die Festplatte ganz voll. Lösche eine große Datei von Hand und prüfe noch einmal."
: > "$PE_DONE"
: > "$PE_REMOVED"
PE_T0=$(date +%s)            # start of this run; part of the identity after a scan
export PE_T0
pe_changed_since() { # path epoch: true when anything in it changed, or when that is unclear
    local stamp hit
    [[ "$2" =~ ^[0-9]+$ ]] || return 0
    stamp=$(date -u -r "$2" '+%Y-%m-%d %H:%M:%S UTC') || return 0
    hit=$(run_with_timeout 60 /usr/bin/find "$1" -newerct "$stamp" -print -quit 2> /dev/null) || return 0
    [[ -n "$hit" ]]
}
# The app creates this file before it sends TERM. Every sink looks at it, because
# a subshell or one of Mole's own traps may outlive the signal.
pe_check_cancel() { [[ ! -e "$PE_TMP/cancel" ]] || exit 143; }
# The entry a sink is working on right now, so a cancel cannot hide a removal.
pe_fly() { printf '%s\0%s\0' "$1" "$2" > "$PE_TMP/inflight"; }
pe_flush() {
    local p="" kb=0
    [[ "$PE_MODE" == live && -s "$PE_TMP/inflight" ]] || return 0
    { IFS= read -r -d '' p && IFS= read -r -d '' kb; } < "$PE_TMP/inflight" || return 0
    if pe_exists "$p"; then
        pe_result "$p" failed 0 "Angehalten. Kann teilweise entfernt sein"
    else
        printf '%s\n' "$kb" >> "$PE_REMOVED"
        pe_result "$p" removed "$((kb * 1024))" ""
    fi
}

# Approved entries: exact path plus identity, as shown in the preview.
PE_PATHS=()
PE_IDS=()
PE_USED=()
PE_OPEN=0 # entries not looked at yet
PE_BLOB="$PE_NL"
PE_HIT=-1
pe_load_pairs() {
    local p i seen=0
    while IFS= read -r -d '' p; do
        IFS= read -r -d '' i || return 1
        [[ "$p" == /* && "$p" != */ && -n "$i" ]] || return 1
        seen=1
        if [[ "$p" == *"$PE_NL"* ]]; then
            pe_result "$p" skipped 0 "Ungewöhnlicher Dateiname. Bitte im Finder löschen"
            continue
        fi
        PE_PATHS[${#PE_PATHS[@]}]="$p"
        PE_IDS[${#PE_IDS[@]}]="$i"
        PE_USED[${#PE_USED[@]}]=0
        PE_OPEN=$((PE_OPEN + 1))
        PE_BLOB+="$p$PE_NL"
    done < "$PE_REQUEST"
    [[ -z "$p" && $seen -eq 1 ]]
}
pe_find() { # exact match only, never a prefix or pattern
    local k i n=${#PE_PATHS[@]} from=$((PE_HIT + 1)) # Mole mostly keeps the order of the search
    PE_HIT=-1
    case "$PE_BLOB" in *"$PE_NL$1$PE_NL"*) ;; *) return 1 ;; esac
    for ((i = 0; i < n; i++)); do
        k=$(((from + i) % n))
        if [[ "${PE_PATHS[k]}" == "$1" ]]; then
            PE_HIT=$k
            return 0
        fi
    done
    return 1
}
pe_use() {
    [[ "${PE_USED[$1]}" == 0 ]] || return 0
    PE_USED[$1]=1
    PE_OPEN=$((PE_OPEN - 1))
}
pe_result() { # path status bytes reason
    : > "$PE_TMP/inflight"
    [[ "$1" == *"$PE_NL"* ]] || printf '%s\0' "$1" >> "$PE_DONE" # never among PE_PATHS
    pe_emit result "$@"
}
pe_report_rest() { # one pass: thousands of entries must not reread the list each time
    local p
    [[ ${#PE_PATHS[@]} -gt 0 ]] || return 0
    tr '\0' '\n' < "$PE_DONE" > "$PE_TMP/done.txt" &&
        printf '%s\n' "${PE_PATHS[@]}" > "$PE_TMP/all.txt" &&
        LC_ALL=C /usr/bin/awk 'FILENAME == ARGV[1] { d[$0]; next } !($0 in d) { d[$0]; print }' \
            "$PE_TMP/done.txt" "$PE_TMP/all.txt" > "$PE_TMP/rest.txt" || pe_die "Der Abschluss konnte nicht geprüft werden."
    while IFS= read -r p; do pe_result "$p" skipped 0 "$1"; done < "$PE_TMP/rest.txt"
}
pe_exists() { [[ -e "$1" || -L "$1" ]]; }
pe_clone() { # original new: fail closed if Mole renamed a function we rely on
    local body
    body=$(declare -f "$1") || pe_die "Der Mole-Kern passt nicht zu dieser App ($1)."
    eval "$2 () ${body#*\(\)}"
}
pe_need() {
    local f
    for f in "$@"; do declare -F "$f" > /dev/null || pe_die "Der Mole-Kern passt nicht zu dieser App ($f)."; done
}
pe_no_admin() {
    request_sudo_access() { return 1; }
    request_sudo() { return 1; }
    ensure_sudo_session() { return 1; }
    adopt_sudo_session() { return 1; }
    has_sudo_session() { return 1; }
}
# Session totals come from what really went away, not from Mole's dry-run sums.
pe_wrap_session_end() {
    pe_clone log_operation_session_end pe_orig_session_end
    log_operation_session_end() {
        local n=0 kb=0 s
        while IFS= read -r s; do
            n=$((n + 1))
            kb=$((kb + s))
        done < "$PE_REMOVED"
        pe_orig_session_end "$1" "$n" "$kb"
    }
}
if [[ "$PE_ACT" == true && "$PE_CMD" != uninstall ]]; then
    pe_load_pairs || pe_die "Die Auswahl ist leer oder unlesbar."
    if [[ ${#PE_PATHS[@]} -eq 0 ]]; then
        pe_emit end ok
        exit 0
    fi
fi

# ---------------------------------------------------------------- Trash moves
# Order: Mole's own way (/usr/bin/trash for single files, a same-volume move for
# apps and leftovers, which Finder cannot put back), then the same-volume move.
# Finder is asked only for an app another account owns, because only Finder can
# show the system's password dialog. A failed move never becomes a deletion.
pe_wrap_trash() {
    pe_need _mole_move_path_to_user_trash _mole_trash_target_still_safe
    pe_clone _mole_move_to_trash pe_orig_move_to_trash
    _mole_move_to_trash() {
        local rc=0
        [[ "${2:-false}" == false ]] || return 1
        if [[ "$1" == *.app && -d "$1" && ! -L "$1" && ! -O "$1" ]]; then
            _mole_trash_target_still_safe "$1" "${3:-}" "${4:-}" "${5:-}" "${6:-}" || return $?
            run_with_timeout 180 /usr/bin/osascript - "$1" > /dev/null << 'APPLESCRIPT' || rc=$?
on run argv
    set p to POSIX file (item 1 of argv)
    with timeout of 170 seconds
        tell application "Finder" to delete p
    end timeout
end run
APPLESCRIPT
            [[ $rc -eq 0 ]] && ! pe_exists "$1" && return 0
            printf '%s' "Der Finder hat das nicht bestätigt. Ist sein Passwortfenster noch offen, kann die App noch in den Papierkorb wandern" > "$PE_TMP/why"
            return 1
        fi
        pe_orig_move_to_trash "$@" || rc=$?
        if [[ $rc -ne 0 ]] && ! mole_rc_timeout_or_signal "$rc" && pe_exists "$1"; then
            rc=0
            _mole_move_path_to_user_trash "$1" false "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}" || rc=$?
        fi
        return "$rc"
    }
}

case "$PE_CMD" in
    # ------------------------------------------------------------------ Caches
    scan-clean | remove-clean | scan-trashcan | remove-trashcan)
        # shellcheck source=/dev/null
        source "$PE_ROOT/bin/clean.sh"
        DRY_RUN=true
        CLEAN_PREVIEW_FINAL_FILE="$PE_TMP/clean-list.txt" # never the user's own list
        pe_no_admin
        start_legacy_analyzer_cache_sweep() { return 0; } # deletes without a preview row
        check_tcc_permissions() { return 0; }
        pe_need safe_remove _mole_snapshot_path_identity append_dry_run_cleanup_target perform_cleanup \
            start_cleanup clean_trash _safe_clean_impl safe_find_delete mole_rc_timeout \
            clean_xcode_documentation_cache _clean_codex_daemon_releases_locked _clean_chromium_old_versions \
            _mail_attachment_delete_guard _cached_device_firmware_delete_guard _autodesk_fusion_delete_guard_allows

        # Which Mole function recorded this row? Only recorders whose real run
        # removes exactly this path with safe_remove are allowed.
        pe_classify() {
            local f
            PE_BLOCK=""
            PE_RECORDER=""
            for f in "${FUNCNAME[@]}"; do
                case "$f" in
                    safe_sudo_remove | safe_sudo_find_delete | clean_deep_system | clean_orphaned_system_services | \
                        clean_xcode_system_coresimulator_caches | clean_xcode_documentation_cache)
                        PE_BLOCK="Braucht Administratorrechte, das macht Purge nicht"
                        return 0
                        ;;
                    clean_time_machine_failed_backups | clean_orphaned_container_stubs | _clean_codex_daemon_releases_locked)
                        PE_BLOCK="Das kann nur das zugehörige Programm sauber entfernen"
                        return 0
                        ;;
                    _clean_chromium_old_versions)
                        PE_BLOCK="Liegt in einer installierten App, Purge ändert keine Apps"
                        return 0
                        ;;
                    mole_delete | safe_remove_symlink)
                        PE_BLOCK="Wird von Purge nicht unterstützt"
                        return 0
                        ;;
                esac
                [[ -n "$PE_RECORDER" ]] && continue
                case "$f" in
                    pe_* | append_dry_run_cleanup_target | record_dry_run_cleanup_target | \
                        mole_record_user_sink_dry_run_target | _record_file_ops_dry_run_target) ;;
                    *) PE_RECORDER="$f" ;;
                esac
            done
            case "$PE_RECORDER" in
                _safe_clean_impl | safe_remove | safe_find_delete | clean_trash | _clean_mail_downloads | \
                    clean_edge_updater_old_versions | clean_handoff_pasteboard_cache | process_container_cache | \
                    clean_group_container_caches | clean_application_support_logs | _process_ipsw_file | \
                    clean_xcode_device_support | clean_codex_crashpad_pending | clean_service_worker_cache | \
                    clean_python_bytecode_cache_group | clean_ds_store_tree | clean_xcode_derived_data | \
                    clean_autodesk_fusion_old_bundles) ;;
                *) PE_BLOCK="Das kann nur das zugehörige Programm sauber entfernen" ;;
            esac
        }

        # Caches change all the time, that is their job. Everything else must be
        # untouched since the scan, contents included.
        pe_may_change() {
            [[ "$PE_CMD" != *-trashcan && "${1%/*}" != "$HOME" ]] || return 1
            case "${CURRENT_SECTION:-}" in
                Browsers | "Developer tools" | "App caches" | "Cloud & Office" | "Apps & utilities" | Virtualization | "Application Support") return 0 ;;
                "User essentials")
                    case "$1" in */Library/Logs* | */DiagnosticReports* | */tmp* | *.log | */Caches/*) return 0 ;; esac
                    ;;
            esac
            return 1
        }

        # Mole's guards for this one item, with the full live checks.
        pe_guards_agree() {
            local rc=0
            if [[ -n "$_MOLE_SAFE_REMOVE_FINAL_GUARD" ]]; then
                # safe_remove ignores an unknown guard name, so refuse here.
                declare -F "$_MOLE_SAFE_REMOVE_FINAL_GUARD" > /dev/null || return 1
            fi
            if [[ "$PE_RECORDER" == _safe_clean_impl && -n "${delete_guard:-}" ]]; then
                "$delete_guard" "$1" || rc=$?
                [[ $rc -eq 0 ]] || return "$rc"
                if [[ "${_MOLE_SAFE_CLEAN_BOUND_PATH:-}" == "$1" ]]; then
                    [[ "$_MOLE_SAFE_CLEAN_EXPECTED_PARENT" == "$pe_parent" &&
                        "$_MOLE_SAFE_CLEAN_EXPECTED_PARENT_ID" == "$pe_parent_id" &&
                        "$_MOLE_SAFE_CLEAN_EXPECTED_TARGET_ID" == "$pe_target_id" ]] || return 1
                fi
            fi
            return 0
        }

        pe_clone append_dry_run_cleanup_target pe_orig_append
        append_dry_run_cleanup_target() {
            local pe_path="$1" pe_kb="${2:-0}" pe_known="${4:-true}" PE_BLOCK="" PE_RECORDER="" pe_note="" rc=0
            [[ "$pe_kb" =~ ^[0-9]+$ ]] || {
                pe_kb=0
                pe_known=false
            }
            pe_classify
            [[ "$pe_path" != *"$PE_NL"* ]] || PE_BLOCK="Ungewöhnlicher Dateiname. Bitte im Finder löschen"
            _mole_snapshot_path_identity "$pe_path" || return 1
            local pe_parent="$_MOLE_PATH_SNAPSHOT_PARENT" pe_parent_id="$_MOLE_PATH_SNAPSHOT_PARENT_ID"
            local pe_target_id="$_MOLE_PATH_SNAPSHOT_TARGET_ID"
            local pe_id="$pe_parent_id|$pe_target_id"

            if [[ "$PE_ACT" != true ]]; then
                local pe_source=clean
                [[ "$PE_CMD" == scan-trashcan ]] && pe_source=trash
                [[ "$pe_known" == true ]] || pe_note="Größe nicht gemessen"
                pe_emit item "$pe_source" "${CURRENT_SECTION:-}" "$pe_path" "$((pe_kb * 1024))" \
                    "$([[ "$pe_known" == true ]] && echo 1 || echo 0)" "$pe_id|$PE_T0" "$PE_BLOCK" "$pe_note"
                pe_orig_append "$@"
                return $?
            fi

            # Not approved: neither removed nor counted.
            pe_find "$pe_path" || return 1
            [[ "${PE_USED[PE_HIT]}" == 0 ]] || return 1
            local pe_index=$PE_HIT
            if [[ -n "$PE_BLOCK" ]]; then
                pe_use "$pe_index"
                pe_result "$pe_path" skipped 0 "$PE_BLOCK"
                pe_stop_if_complete
                return 1
            fi
            pe_use "$pe_index"
            if [[ "${PE_IDS[pe_index]%|*}" != "$pe_id" ]] ||
                { ! pe_may_change "$pe_path" && pe_changed_since "$pe_path" "${PE_IDS[pe_index]##*|}"; }; then
                pe_result "$pe_path" skipped 0 "Hat sich seit der Suche geändert"
                pe_stop_if_complete
                return 1
            fi

            # Only from here to the end of this call may anything be removed.
            local _MOLE_SAFE_REMOVE_FINAL_GUARD="${_MOLE_SAFE_REMOVE_FINAL_GUARD:-}"
            case "$PE_RECORDER" in # guards Mole sets only in its own live branch
                _clean_mail_downloads) _MOLE_SAFE_REMOVE_FINAL_GUARD=_mail_attachment_delete_guard ;;
                _process_ipsw_file) _MOLE_SAFE_REMOVE_FINAL_GUARD=_cached_device_firmware_delete_guard ;;
                clean_autodesk_fusion_old_bundles) _MOLE_SAFE_REMOVE_FINAL_GUARD=_autodesk_fusion_delete_guard_allows ;;
            esac
            local MOLE_DRY_RUN="$MOLE_DRY_RUN" DRY_RUN=false
            pe_guards_agree "$pe_path" || rc=$?
            if [[ $rc -ne 0 ]]; then
                pe_result "$pe_path" skipped 0 "Wird gerade benutzt oder ist geschützt"
                [[ $rc -ge 128 ]] && return "$rc"
                pe_stop_if_complete
                return 1
            fi
            if [[ "$PE_MODE" != live ]]; then
                pe_result "$pe_path" would "$((pe_kb * 1024))" ""
                pe_stop_if_complete
                return 0
            fi
            pe_check_cancel
            pe_fly "$pe_path" "$pe_kb"
            MOLE_DRY_RUN=0
            safe_remove "$pe_path" true "$pe_kb" "" "$pe_parent" "$pe_parent_id" "$pe_target_id" || rc=$?
            MOLE_DRY_RUN=1
            if [[ $rc -eq 0 ]] && ! pe_exists "$pe_path"; then
                printf '%s\n' "$pe_kb" >> "$PE_REMOVED"
                pe_result "$pe_path" removed "$((pe_kb * 1024))" ""
            else
                pe_result "$pe_path" failed 0 "Mole hat das Löschen abgelehnt oder nicht beendet"
                [[ $rc -ge 128 ]] && return "$rc"
                rc=1 # 124 would cancel the rest of the scan
            fi
            pe_stop_if_complete
            return "$rc"
        }
        # Nothing left to look for: end the scan early. A subshell cannot end it.
        pe_stop_if_complete() {
            [[ ${BASH_SUBSHELL:-0} -eq 0 ]] || return 0
            [[ $PE_OPEN -le 0 ]] || return 0
            pe_finish_clean
        }
        pe_finish_clean() {
            [[ "$PE_ACT" != true ]] || pe_report_rest "Mole bietet das nicht mehr an"
            cleanup EXIT 0
            trap - EXIT
            pe_emit end ok
            exit 0
        }

        pe_clone scan_installed_apps pe_orig_scan_installed
        scan_installed_apps() { # without the full app list Mole skips leftovers, so say so
            local rc=0
            pe_orig_scan_installed "$@" || rc=$?
            [[ $rc -eq 0 || "$PE_ACT" == true ]] || pe_emit note "Reste gelöschter Apps wurden nicht gesucht, weil eine installierte App nicht lesbar ist${MOLE_APP_SCAN_FAILURE_DETAIL:+: $MOLE_APP_SCAN_FAILURE_DETAIL}"
            return "$rc"
        }
        pe_clone cleanup pe_orig_cleanup
        cleanup() { # runs first in every trap and closes the log session
            local pe_last=$?
            pe_flush
            pe_orig_cleanup "${1:-EXIT}" "${2:-$pe_last}"
        }
        pe_clone start_section pe_orig_start_section
        start_section() {
            case "$1" in
                "User essentials") pe_emit progress "Caches und Protokolle" ;;
                "App caches") pe_emit progress "App-Zwischenspeicher" ;;
                "Browsers") pe_emit progress "Browser-Caches" ;;
                "Cloud & Office") pe_emit progress "Cloud und Office" ;;
                "Developer tools") pe_emit progress "Entwickler-Caches" ;;
                "Apps & utilities") pe_emit progress "Programme und Werkzeuge" ;;
                "App leftovers") pe_emit progress "Reste gelöschter Apps" ;;
                "Large files") pe_emit progress "Große Dateien" ;;
                *) pe_emit progress "$1" ;;
            esac
            pe_orig_start_section "$@"
        }
        if [[ "$PE_ACT" == true && "$PE_MODE" == live ]]; then
            pe_wrap_session_end
            pe_clone log_operation_session_start pe_orig_session_start
            log_operation_session_start() { # name the session as real, not "clean-dry-run"
                local MOLE_DRY_RUN=0
                pe_orig_session_start "$@"
            }
        fi

        start_cleanup || pe_die "Die Suche konnte nicht vorbereitet werden."
        [[ "$DRY_RUN" == true && "$MOLE_DRY_RUN" == 1 && "$SYSTEM_CLEAN" == false ]] || pe_die "Der Vorschau-Schutz ist nicht aktiv."
        pe_rc=0
        if [[ "$PE_CMD" == *-trashcan ]]; then
            if [[ -d "$HOME/.Trash" ]] && ! ls -A "$HOME/.Trash" > /dev/null 2>&1; then
                pe_emit note "Der Papierkorb ist ohne Festplattenvollzugriff nicht lesbar."
            fi
            CURRENT_SECTION="Trash"
            clean_trash || pe_rc=$?
        else
            clean_trash() { return 0; } # has its own command
            perform_cleanup || pe_rc=$?
        fi
        [[ $pe_rc -lt 128 ]] || exit "$pe_rc"
        [[ $pe_rc -eq 0 ]] || pe_emit note "Ein Teil der Suche hat zu lange gedauert. Die Liste ist unvollständig."
        pe_finish_clean
        ;;

    # --------------------------------------------------------- Project artifacts
    scan-purge | remove-purge)
        MOLE_SKIP_MAIN=1
        # Loading Mole's file would write the folders it found to purge_paths and
        # so freeze the search to them. A search must not write settings.
        save_discovered_paths() { return 0; }
        readonly -f save_discovered_paths
        # shellcheck source=/dev/null
        source "$PE_ROOT/bin/purge.sh"
        unset MOLE_SKIP_MAIN
        pe_no_admin
        pe_need _mole_purge_final_remove_guard clean_project_artifacts perform_purge start_purge \
            select_purge_categories confirm_purge_cleanup
        [[ "$PE_MODE" != live ]] || pe_wrap_session_end
        pe_clone safe_remove pe_orig_safe_remove
        # Called by clean_project_artifacts with its arrays in scope.
        select_purge_categories() {
            local pe_i pe_n=${#item_paths[@]} pe_csv="" pe_id pe_block pe_note pe_kb
            [[ $# -eq $pe_n && $pe_n -gt 0 && ${#item_expected_target_ids[@]} -eq $pe_n &&
                ${#item_expected_parent_ids[@]} -eq $pe_n && ${#item_activity_states[@]} -eq $pe_n &&
                ${#item_cloud_flags[@]} -eq $pe_n && ${#item_sizes[@]} -eq $pe_n &&
                ${#item_size_unknown_flags[@]} -eq $pe_n ]] || return 1
            [[ "$PURGE_RUN_OUTCOME" != incomplete ]] || pe_emit note "Einige Projektordner konnten nicht gelesen werden."
            for ((pe_i = 0; pe_i < pe_n; pe_i++)); do
                # The activity state is part of the identity: Mole treats a selected
                # "recent" row as an explicit override, so it must be what was shown.
                pe_id="${item_expected_parent_ids[pe_i]}|${item_expected_target_ids[pe_i]}|${item_activity_states[pe_i]}"
                [[ "${item_paths[pe_i]}" != *"$PE_NL"* ]] || continue
                pe_kb="${item_sizes[pe_i]}"
                [[ "$pe_kb" =~ ^[0-9]+$ ]] || pe_kb=0
                pe_block=""
                [[ "${item_cloud_flags[pe_i]}" != true ]] || pe_block="Liegt in einem Cloud-Ordner und würde auch dort gelöscht"
                if [[ "$PE_ACT" != true ]]; then
                    case "${item_activity_states[pe_i]}" in
                        old) pe_note="" ;;
                        recent) pe_note="In den letzten Tagen benutzt" ;;
                        *) pe_note="Unklar, ob das Projekt gerade benutzt wird" ;;
                    esac
                    pe_emit item project "Projekte" "${item_paths[pe_i]}" "$((pe_kb * 1024))" \
                        "$([[ "${item_size_unknown_flags[pe_i]}" == true ]] && echo 0 || echo 1)" "$pe_id|$PE_T0" "$pe_block" "$pe_note"
                    continue
                fi
                pe_find "${item_paths[pe_i]}" || continue
                [[ "${PE_USED[PE_HIT]}" == 0 ]] || return 1
                PE_USED[PE_HIT]=1
                if [[ -n "$pe_block" ]]; then
                    pe_result "${item_paths[pe_i]}" skipped 0 "$pe_block"
                elif [[ "${PE_IDS[PE_HIT]%|*}" != "$pe_id" ]] || pe_changed_since "${item_paths[pe_i]}" "${PE_IDS[PE_HIT]##*|}"; then
                    pe_result "${item_paths[pe_i]}" skipped 0 "Hat sich seit der Suche geändert"
                else
                    pe_csv+="${pe_csv:+,}$pe_i"
                fi
            done
            [[ "$PE_ACT" == true && -n "$pe_csv" ]] || return 1
            PURGE_SELECTION_RESULT="$pe_csv"
        }
        confirm_purge_cleanup() {
            local pe_idx
            [[ "$PE_ACT" == true && ${#selected_indices[@]} -gt 0 && "$1" == "${#selected_indices[@]}" ]] || return 1
            for pe_idx in "${selected_indices[@]}"; do pe_find "${item_paths[pe_idx]}" || return 1; done
        }
        safe_remove() { # second, independent allowlist right at the sink
            local pe_rc=0 pe_kb="${3:-0}"
            [[ "$pe_kb" =~ ^[0-9]+$ ]] || pe_kb=0
            [[ "$PE_ACT" == true ]] && pe_find "$1" && pe_exists "$1" || return 1
            pe_check_cancel
            pe_emit progress "$1"
            pe_fly "$1" "$pe_kb"
            pe_orig_safe_remove "$@" || pe_rc=$?
            if [[ "$PE_MODE" == live ]]; then
                if [[ $pe_rc -eq 0 ]] && ! pe_exists "$1"; then
                    printf '%s\n' "$pe_kb" >> "$PE_REMOVED"
                    pe_result "$1" removed "$((pe_kb * 1024))" ""
                else
                    pe_result "$1" failed 0 "Mole hat das Löschen abgelehnt oder nicht beendet"
                fi
            elif [[ $pe_rc -eq 0 ]]; then
                pe_result "$1" would "$((pe_kb * 1024))" ""
            else
                pe_result "$1" skipped 0 "Wird gerade benutzt oder ist geschützt"
            fi
            return "$pe_rc"
        }
        pe_finish_purge() {
            local rc=$?
            trap - EXIT
            pe_flush
            cleanup
            if [[ $rc -ge 128 ]]; then
                [[ -z "${_MOLE_OPLOG_RUN_COMMAND:-}" ]] || log_operation_session_end purge 0 0
                exit "$rc"
            fi
            # Mole ends with 1 only for these two outcomes; anything else crashed.
            case "$rc:${PURGE_RUN_OUTCOME:-}" in
                0:* | 1:scan_failed | 1:incomplete) ;;
                *)
                    pe_emit end fail "Die Projektsuche ist abgebrochen."
                    exit 1
                    ;;
            esac
            [[ "$PE_ACT" != true ]] || pe_report_rest "Ließ sich gerade nicht sicher prüfen oder ist geschützt. Versuche es später noch einmal"
            case "${PURGE_RUN_OUTCOME:-}" in
                scan_failed | incomplete) pe_emit note "Die Projektsuche ist unvollständig." ;;
            esac
            pe_emit end ok
            exit 0
        }
        # Without a terminal on stdin Mole selects every old artifact by itself and
        # skips selection and confirmation, in a dry run too. So give it one.
        exec 0< /dev/ptmx || pe_die "Die Auswahl konnte nicht abgesichert werden."
        [[ -t 0 && -z "${MOLE_PURGE_YES:-}" ]] || pe_die "Die Auswahl konnte nicht abgesichert werden."
        trap pe_finish_purge EXIT
        trap 'exit 130' INT TERM
        pe_emit progress "Projekte werden durchsucht"
        start_purge
        perform_purge # bare call under set -e, exactly like upstream
        exit 0
        ;;

    # --------------------------------------------------------- Installer files
    scan-installer | remove-installer)
        # shellcheck source=/dev/null
        source "$PE_ROOT/lib/core/common.sh"
        MOLE_TEST_MODE=1 # not exported; only keeps installer.sh from starting its menu
        # shellcheck source=/dev/null
        source "$PE_ROOT/bin/installer.sh" # top level: its arrays must stay global
        unset MOLE_TEST_MODE
        pe_no_admin
        pe_need collect_installers build_installer_delete_plan execute_installer_delete_plan \
            reset_installer_delete_results mole_deletion_identity is_path_whitelisted _mole_user_sink_refuses_on_ownership
        load_mole_whitelist || pe_die "Die Schutzliste ist nicht lesbar." # upstream does not check it here
        export MOLE_DELETE_MODE=permanent MOLE_CURRENT_COMMAND=installer
        pe_clone mole_delete pe_orig_mole_delete
        mole_delete() {
            local pe_rc=0 pe_bytes pe_index
            [[ "$PE_ACT" == true ]] && pe_find "$1" || return 1
            pe_index=$PE_HIT
            pe_bytes="${PE_IDS[pe_index]##*|}"
            if [[ "${3:-}" != "${PE_IDS[pe_index]%|*}" ]] || is_path_whitelisted "$1" || _mole_user_sink_refuses_on_ownership "$1"; then
                pe_result "$1" skipped 0 "Hat sich seit der Suche geändert oder ist geschützt"
                return 1
            fi
            pe_check_cancel
            pe_fly "$1" "$((pe_bytes / 1024))"
            pe_orig_mole_delete "$@" || pe_rc=$?
            if [[ "$PE_MODE" == live ]]; then
                if [[ $pe_rc -eq 0 ]] && ! pe_exists "$1"; then
                    printf '%s\n' "$((pe_bytes / 1024))" >> "$PE_REMOVED"
                    pe_result "$1" removed "$pe_bytes" ""
                else
                    pe_result "$1" failed 0 "Mole hat das Löschen abgelehnt oder nicht beendet"
                fi
            elif [[ $pe_rc -eq 0 ]]; then
                pe_result "$1" would "$pe_bytes" ""
            else
                pe_result "$1" skipped 0 "Wird gerade benutzt oder ist geschützt"
            fi
            return "$pe_rc"
        }
        # Upstream gives all folders one shared 30 s budget and drops the whole list
        # when it runs out. Here every folder has its own, and a folder that fails is
        # named. Each file is still checked on its own, so other folders stay valid.
        # $deadline belongs to collect_installers, which called us.
        pe_need scan_installers_in_path mole_rc_signal
        scan_all_installers() {
            local path rc
            for path in "${INSTALLER_SCAN_PATHS[@]}"; do
                rc=0
                scan_installers_in_path "$path" "$((SECONDS + 90))" || rc=$?
                mole_rc_signal "$rc" && return "$rc"
                [[ $rc -eq 0 ]] || pe_emit note "Installationsdateien: ${path/#"$HOME"/~} konnte nicht vollständig gelesen werden."
            done
            deadline=$((SECONDS + 60))
            return 0
        }
        pe_emit progress "Installationsdateien"
        pe_rc=0
        collect_installers || pe_rc=$?
        [[ $pe_rc -lt 128 ]] || exit "$pe_rc"
        [[ $pe_rc -le 1 ]] || pe_emit note "Installationsdateien konnten nicht vollständig gesucht werden."
        pe_idx=()
        if [[ $pe_rc -eq 0 ]]; then
            for ((pe_n = 0; pe_n < ${#INSTALLER_PATHS[@]}; pe_n++)); do
                pe_p="${INSTALLER_PATHS[pe_n]}"
                if is_path_whitelisted "$pe_p" || _mole_user_sink_refuses_on_ownership "$pe_p"; then continue; fi
                pe_id=$(mole_deletion_identity "$pe_p") || continue
                pe_id="$pe_id|${INSTALLER_SIZES[pe_n]}"
                if [[ "$PE_ACT" != true ]]; then
                    pe_emit item installer "Installer" "$pe_p" "${INSTALLER_SIZES[pe_n]}" 1 "$pe_id" "" ""
                elif pe_find "$pe_p" && [[ "${PE_USED[PE_HIT]}" == 0 ]]; then
                    PE_USED[PE_HIT]=1
                    if [[ "${PE_IDS[PE_HIT]}" == "$pe_id" ]]; then
                        pe_idx[${#pe_idx[@]}]=$pe_n
                    else
                        pe_result "$pe_p" skipped 0 "Hat sich seit der Suche geändert"
                    fi
                fi
            done
        fi
        if [[ ${#pe_idx[@]} -gt 0 ]]; then
            reset_installer_delete_results
            pe_rc=0
            pe_wrap_session_end
            log_operation_session_start installer
            trap 'trap - EXIT; pe_flush; log_operation_session_end installer 0 0; cleanup; exit 143' INT TERM
            build_installer_delete_plan "${pe_idx[@]}" || pe_rc=$?
            [[ $pe_rc -ne 0 ]] || execute_installer_delete_plan || pe_rc=$?
            log_operation_session_end installer
            [[ $pe_rc -lt 128 ]] || exit "$pe_rc"
        fi
        [[ "$PE_ACT" != true ]] || pe_report_rest "Mole bietet das nicht mehr an oder schützt es"
        pe_emit end ok
        ;;

    # ------------------------------------------------------------------- Apps
    list-apps | plan-uninstall | uninstall)
        export MOLE_DELETE_MODE=trash MOLE_CURRENT_COMMAND=uninstall
        # shellcheck source=/dev/null
        source "$PE_ROOT/bin/uninstall.sh"
        MOLE_UNINSTALL_FAILED_APPS=0
        MOLE_UNINSTALL_WITH_DATA=0 # personal data always stays
        pe_no_admin
        pe_need scan_applications load_applications uninstall_app_index_for_path batch_uninstall_applications \
            _batch_preview_and_confirm _batch_render_summary _uninstall_prepare_data_review \
            _uninstall_apply_data_selection decode_file_list append_line get_file_owner get_path_size_kb \
            brew_uninstall_cask force_kill_app remove_login_item remove_apps_from_dock \
            bootout_login_item_helpers unregister_app_bundle mole_deletion_identity _mole_move_path_to_user_trash \
            refresh_launch_services_after_uninstall mole_sizing_would_ask_for_app_data
        pe_emit progress "Apps werden gelesen"
        pe_file=$(scan_applications) || pe_die "Die installierten Apps konnten nicht gelesen werden."
        load_applications "$pe_file" || pe_die "Die installierten Apps konnten nicht gelesen werden."

        if [[ "$PE_CMD" == list-apps ]]; then
            for pe_row in "${apps_data[@]+"${apps_data[@]}"}"; do
                IFS='|' read -r _ pe_app pe_name pe_bundle _ _ pe_kb <<< "$pe_row"
                [[ "$pe_kb" =~ ^[0-9]+$ ]] || pe_kb=0
                pe_source="Direkt"
                pe_cask=""
                if [[ -d "$pe_app/Contents/_MASReceipt" ]]; then
                    pe_source="App Store"
                elif is_homebrew_available; then
                    pe_cask=$(get_brew_cask_name "$pe_app" 2> /dev/null || true)
                    [[ -z "$pe_cask" ]] || pe_source="Homebrew"
                fi
                pe_emit app "$pe_app" "$pe_name" "$pe_bundle" "$pe_source" "$pe_cask" "$((pe_kb * 1024))"
            done
            pe_emit end ok
            exit 0
        fi

        # Never through Mole: package manager runs, killing apps, login items,
        # Dock and LaunchServices rebuilds. None of them has a preview row.
        brew_uninstall_cask() { return 1; }
        force_kill_app() { return 1; }
        remove_login_item() { return 0; }
        remove_apps_from_dock() { return 0; }
        refresh_launch_services_after_uninstall() { return 0; }
        bootout_login_item_helpers() { return 0; } # its label comes from the app's own plist
        unregister_app_bundle() { return 0; }
        pe_wrap_trash

        PE_ALLOW="$PE_NL"
        pe_allowed() { case "$PE_ALLOW" in *"$PE_NL$1$PE_NL"*) return 0 ;; *) return 1 ;; esac }
        pe_clone unload_launch_plist pe_orig_unload
        unload_launch_plist() {
            pe_allowed "$1" || return 0
            pe_orig_unload "$@"
        }
        # Second gate at both removal sinks.
        pe_clone mole_delete pe_orig_mole_delete
        mole_delete() {
            [[ "$MOLE_DELETE_MODE" == trash ]] && pe_allowed "$1" || return 1
            pe_check_cancel
            pe_emit progress "$1"
            pe_orig_mole_delete "$@"
        }
        pe_clone _mole_move_to_trash_batch pe_orig_trash_batch
        _mole_move_to_trash_batch() {
            local p
            for p in "$@"; do pe_allowed "$p" || return 1; done
            pe_orig_trash_batch "$@"
        }
        pe_clone _mole_move_path_to_user_trash pe_orig_user_trash
        _mole_move_path_to_user_trash() { # the batch move calls this once per path
            pe_check_cancel
            pe_orig_user_trash "$@"
        }
        pe_entry_id() { mole_deletion_identity "$1" || printf 'none\n'; }
        pe_entry_unchanged() {
            local p i
            while IFS= read -r -d '' p && IFS= read -r -d '' i; do
                [[ "$p" != "$1" ]] || { [[ "$i" != none && "$i" == "$(pe_entry_id "$1")" ]] && return 0; }
            done < "$PE_TMP/ids"
            return 1
        }
        pe_clone _batch_scan_app_details pe_orig_scan_details
        _batch_scan_app_details() {
            local rc=0
            pe_orig_scan_details || rc=$?
            if [[ ${#blocked_apps[@]} -gt 0 ]]; then
                pe_plan_refused "Diese App hat ein eigenes Deinstallationsprogramm. Benutze bitte das."
            elif [[ ${#manual_removal_apps[@]} -gt 0 ]]; then
                pe_plan_refused "macOS schützt diese App. Lege sie im Finder selbst in den Papierkorb."
            fi
            return "$rc"
        }
        _batch_render_summary() {
            brew_apps_removed=0
            [[ ${#success_items[@]} -eq 0 ]] || : > "$PE_TMP/ok"
        }
        pe_plan_refused() {
            : > "$PE_TMP/refused"
            if [[ "$PE_ACT" == true ]]; then
                printf '%s' "$1" > "$PE_TMP/refused"
            else
                pe_emit plan "$PE_APP" "$(basename "$PE_APP" .app)" 0 "$1" "" ""
            fi
        }
        pe_measure() { # container sizes would raise a privacy prompt, so 0 = not measured
            PE_KB=0
            mole_sizing_would_ask_for_app_data "$1" && return 0
            local rc=0 kb
            kb=$(get_path_size_kb "$1") || rc=$?
            mole_rc_signal "$rc" && return "$rc"
            [[ $rc -eq 0 && "$kb" =~ ^[0-9]+$ ]] && PE_KB="$kb"
            return 0
        }
        _batch_preview_and_confirm() {
            [[ ${#app_details[@]} -eq 1 ]] || return 3
            local -a _review_original_details=("${app_details[@]}")
            local -a _review_auto_files=() _review_personal_files=() _review_app_sizes=()
            local -a _review_personal_paths=() _review_selected_paths=()
            _uninstall_prepare_data_review || return $?
            local name app id kb files system sensitive sudo_flag brew_flag cask diag review helpers guard ident oid print info sel
            # shellcheck disable=SC2034
            IFS='|' read -r name app id kb files system sensitive sudo_flag brew_flag cask diag review helpers guard ident oid print info sel <<< "${app_details[0]}"
            [[ "$app" == "$PE_APP" ]] || return 3
            local refuse="" note="" running=0 p kind body keep=""
            case "$PE_ROOT/" in "$app"/*) refuse="Purge kann sich nicht selbst entfernen." ;; esac
            if [[ -z "$refuse" && "$brew_flag" == true ]]; then
                refuse="Mit Homebrew installiert. Entferne sie im Terminal mit: brew uninstall --cask $cask"
            elif [[ -z "$refuse" && "$sudo_flag" != false ]]; then
                refuse="Dein Benutzerkonto darf diese App nicht entfernen."
            elif [[ -z "$refuse" && "$("$STAT_BSD" -f %d "$app")" != "$("$STAT_BSD" -f %d "$HOME")" ]]; then
                refuse="Die App liegt auf einem anderen Laufwerk."
            fi
            [[ "$(get_file_owner "$app")" == "$(id -un)" ]] || note="macOS fragt über den Finder nach deinem Passwort."
            [[ ${#running_apps[@]} -eq 0 ]] || running=1

            if [[ "$PE_ACT" != true ]]; then
                : > "$PE_TMP/refused" # a plan was sent
                pe_emit plan "$app" "$name" "$running" "$refuse" "$ident|$info" "$note"
                kb="${_review_app_sizes[0]:-0}"
                [[ "$kb" =~ ^[0-9]+$ ]] || kb=0
                pe_emit entry "$app" app "$app" "$((kb * 1024))" "$(pe_entry_id "$app")"
                for kind in leftover personal system; do
                    case "$kind" in
                        leftover) body="${_review_auto_files[0]}" ;;
                        personal) body="${_review_personal_files[0]}" ;;
                        system) body=$(decode_file_list "$review" "$name") ;;
                    esac
                    while IFS= read -r p; do
                        [[ -n "$p" ]] || continue
                        pe_measure "$p" || return $?
                        pe_emit entry "$app" "$kind" "$p" "$((PE_KB * 1024))" "$(pe_entry_id "$p")"
                    done <<< "$body"
                done
                return 4
            fi

            [[ $running -eq 0 ]] || refuse="Die App läuft noch."
            [[ -z "$refuse" ]] || {
                printf '%s' "$refuse" > "$PE_TMP/refused"
                return 3
            }
            if [[ "$ident|$info" != "$PE_APP_ID" ]]; then
                printf '%s' "Die App hat sich seit der Vorschau geändert." > "$PE_TMP/refused"
                return 3
            fi
            # Selection = Mole's fresh automatic list AND what was approved.
            while IFS= read -r p; do
                if [[ -n "$p" ]] && pe_allowed "$p"; then
                    if pe_entry_unchanged "$p"; then
                        keep=$(append_line "$keep" "$p")
                    else printf '%s\n' "$p" >> "$PE_TMP/changed"; fi
                fi
            done <<< "${_review_auto_files[0]}"
            _review_auto_files[0]="$keep"
            _uninstall_apply_data_selection || return $?
            : > "$PE_TMP/sizes"
            kb="${_review_app_sizes[0]:-0}"
            [[ "$kb" =~ ^[0-9]+$ ]] || kb=0
            printf '%s\0%s\0' "$app" "$kb" >> "$PE_TMP/sizes"
            while IFS= read -r p; do
                [[ -n "$p" ]] || continue
                pe_measure "$p" || return $?
                printf '%s\0%s\0' "$p" "$PE_KB" >> "$PE_TMP/sizes"
            done <<< "$keep"
            export MOLE_UNINSTALL_MODE=1
            return 0
        }

        # One app at a time, each in its own process, so state never leaks.
        pe_one_app() {
            local index path
            index=$(uninstall_app_index_for_path "$PE_APP") || return 9
            IFS='|' read -r _ path _ <<< "${apps_data[$index]}"
            [[ "$path" == "$PE_APP" ]] || return 9
            selected_apps=("${apps_data[$index]}")
            files_cleaned=0
            total_size_cleaned=0
            batch_uninstall_applications
        }
        PE_CHILD=""
        PE_BUSY="" # set while the result of the current app is still open
        pe_run_app() {
            local rc=0
            rm -f "$PE_TMP/ok" "$PE_TMP/refused" "$PE_TMP/sizes" "$PE_TMP/changed" "$PE_TMP/why" # SAFE: own files in the app's private request folder
            (
                trap - EXIT INT TERM
                pe_one_app
            ) < /dev/null &
            PE_CHILD=$!
            wait "$PE_CHILD" || rc=$?
            PE_CHILD=""
            return "$rc"
        }
        pe_cancel() {
            trap '' INT TERM
            : > "$PE_TMP/cancel"
            if [[ -n "$PE_CHILD" ]]; then
                kill -TERM "$PE_CHILD" 2> /dev/null || true
                wait "$PE_CHILD" 2> /dev/null || true
            fi
            if [[ "$PE_ACT" == true ]]; then
                [[ -z "$PE_BUSY" ]] || pe_report_app
                log_operation_session_end uninstall
            fi
            exit 143
        }
        # Compare what existed before with what exists now, entry by entry.
        pe_report_app() {
            local pe_why pe_general pe_p pe_kb pe_s pe_v
            pe_why="Mole konnte das nicht in den Papierkorb legen"
            [[ ! -s "$PE_TMP/refused" ]] || pe_why=$(cat "$PE_TMP/refused")
            [[ ! -s "$PE_TMP/why" ]] || pe_why=$(cat "$PE_TMP/why")
            pe_general="$pe_why"
            while IFS= read -r pe_p; do
                [[ -n "$pe_p" ]] || continue
                pe_kb=""
                pe_why="$pe_general"
                if [[ -f "$PE_TMP/sizes" ]]; then
                    while IFS= read -r -d '' pe_s && IFS= read -r -d '' pe_v; do
                        [[ "$pe_s" == "$pe_p" ]] && pe_kb="$pe_v"
                    done < "$PE_TMP/sizes"
                fi
                case "$pe_before" in
                    *"$PE_NL$pe_p$PE_NL"*) ;;
                    *)
                        pe_result "$pe_p" skipped 0 "War schon weg"
                        continue
                        ;;
                esac
                if ! pe_exists "$pe_p"; then
                    printf '%s\n' "${pe_kb:-0}" >> "$PE_REMOVED"
                    pe_result "$pe_p" removed "$((${pe_kb:-0} * 1024))" ""
                elif [[ -s "$PE_TMP/refused" || -z "$pe_kb" ]]; then
                    if [[ -e "$PE_TMP/cancel" ]]; then
                        pe_why="Angehalten"
                    elif [[ -f "$PE_TMP/changed" ]] && grep -Fxq -- "$pe_p" "$PE_TMP/changed"; then
                        pe_why="Hat sich seit der Vorschau geändert"
                    else [[ -s "$PE_TMP/refused" ]] || pe_why="Mole bietet das nicht mehr an oder schützt es"; fi
                    pe_result "$pe_p" skipped 0 "$pe_why"
                elif [[ "$PE_MODE" == preview && -f "$PE_TMP/ok" ]]; then
                    pe_result "$pe_p" would "$((pe_kb * 1024))" ""
                else
                    pe_result "$pe_p" failed 0 "$pe_why"
                fi
            done <<< "$PE_ALLOW"
        }
        trap pe_cancel INT TERM

        if [[ "$PE_ACT" != true ]]; then
            pe_apps=()
            while IFS= read -r -d '' PE_APP; do pe_apps[${#pe_apps[@]}]="$PE_APP"; done < "$PE_REQUEST"
            for PE_APP in "${pe_apps[@]+"${pe_apps[@]}"}"; do
                pe_emit progress "$(basename "$PE_APP" .app)"
                pe_run_app || true
                [[ -f "$PE_TMP/refused" ]] || pe_plan_refused "Mole kann diese App gerade nicht prüfen."
            done
            pe_emit end ok
            exit 0
        fi

        # Request: "app" path identity, then "entry" path identity... for that app.
        : > "$PE_TMP/ids"
        pe_plan_apps=()
        pe_plan_ids=()
        pe_plan_lists=()
        while IFS= read -r -d '' pe_kind; do
            IFS= read -r -d '' pe_p && IFS= read -r -d '' pe_id || pe_die "Die Auswahl ist unlesbar."
            [[ "$pe_p" == /* && "$pe_p" != *"$PE_NL"* ]] || pe_die "Die Auswahl ist unlesbar."
            pe_last=$((${#pe_plan_apps[@]} - 1))
            case "$pe_kind" in
                app)
                    [[ -n "$pe_id" ]] || pe_die "Die Auswahl ist unlesbar."
                    pe_plan_apps[${#pe_plan_apps[@]}]="$pe_p"
                    pe_plan_ids[${#pe_plan_ids[@]}]="$pe_id"
                    pe_plan_lists[${#pe_plan_lists[@]}]="$PE_NL"
                    ;;
                entry)
                    [[ $pe_last -ge 0 && -n "$pe_id" ]] || pe_die "Die Auswahl ist unlesbar."
                    printf '%s\0%s\0' "$pe_p" "$pe_id" >> "$PE_TMP/ids"
                    pe_plan_lists[pe_last]+="$pe_p$PE_NL"
                    ;;
                *) pe_die "Die Auswahl ist unlesbar." ;;
            esac
        done < "$PE_REQUEST"
        [[ ${#pe_plan_apps[@]} -gt 0 ]] || pe_die "Die Auswahl ist leer."

        log_operation_session_start uninstall
        pe_wrap_session_end
        for ((pe_n = 0; pe_n < ${#pe_plan_apps[@]}; pe_n++)); do
            PE_APP="${pe_plan_apps[pe_n]}"
            PE_APP_ID="${pe_plan_ids[pe_n]}"
            PE_ALLOW="${pe_plan_lists[pe_n]}"
            if ! pe_allowed "$PE_APP"; then
                pe_result "$PE_APP" skipped 0 "Nicht freigegeben"
                continue
            fi
            pe_emit progress "$(basename "$PE_APP" .app)"
            # Remember what existed, so "gone" can only mean "moved by this run".
            pe_before="$PE_NL"
            rm -f "$PE_TMP/ok" "$PE_TMP/refused" "$PE_TMP/sizes" "$PE_TMP/changed" "$PE_TMP/why" # SAFE: own files in the app's private request folder
            while IFS= read -r pe_p; do
                [[ -n "$pe_p" ]] && pe_exists "$pe_p" && pe_before+="$pe_p$PE_NL"
            done <<< "$PE_ALLOW"
            PE_BUSY=1
            pe_run_app || true
            pe_report_app
            PE_BUSY=""
        done
        log_operation_session_end uninstall
        pe_emit end ok
        exit 0
        ;;

    # ------------------------------------------------- Single files from the map
    trash)
        # shellcheck source=/dev/null
        source "$PE_ROOT/lib/core/common.sh"
        pe_no_admin
        pe_need mole_delete validate_path_for_deletion should_protect_path mole_deletion_identity \
            _mole_path_is_within_existing_root mole_ascii_lowercase is_path_whitelisted
        load_mole_whitelist || pe_die "Die Schutzliste ist nicht lesbar."
        export MOLE_CURRENT_COMMAND=analyze MOLE_DELETE_MODE=trash
        pe_wrap_trash
        pe_wrap_session_end
        pe_home=$(cd -P "$HOME" && pwd -P)
        # Mole's validator allows ~/Documents or ~/Library itself, so gate first:
        # only the user's own regular files strictly below the home folder.
        pe_file_gate() {
            local p="$1" parent lp lh
            PE_WHY="Ungültiger Pfad"
            [[ "$p" == /* && "$p" != */ && "$p" != *//* && ! "$p" =~ [[:cntrl:]] && ! "$p" =~ (^|/)\.\.?(/|$) ]] || return 1
            PE_WHY="Datei nicht mehr da"
            [[ -f "$p" && ! -L "$p" ]] || return 1
            parent=$(cd -P "${p%/*}/" 2> /dev/null && pwd -P) || return 1
            PE_WHY="Liegt nicht in deinem Benutzerordner"
            mole_ascii_lowercase lp "$parent/${p##*/}"
            mole_ascii_lowercase lh "$pe_home"
            [[ "$lp" == "$lh"/?* ]] || return 1
            PE_WHY="Liegt schon im Papierkorb"
            ! _mole_path_is_within_existing_root "$parent" "$pe_home/.Trash" || return 1
            PE_WHY="Gehört zu einer App. Entferne die ganze App unter „Ungenutzte Apps“"
            [[ "$lp" != *.app/* ]] || return 1
            PE_WHY="Gehört einem anderen Benutzer"
            [[ -O "$p" ]] || return 1
            PE_WHY="Liegt auf einem anderen Laufwerk"
            [[ "$("$STAT_BSD" -f %d "$p")" == "$("$STAT_BSD" -f %d "$pe_home")" ]] || return 1
            PE_WHY="Mole schützt diese Datei"
            ! is_path_whitelisted "$p" || return 1
            ! should_protect_path "$p" && ! should_protect_path "$parent/${p##*/}" || return 1
            validate_path_for_deletion "$p" || return 1
            PE_WHY=""
        }
        log_operation_session_start analyze
        trap 'pe_flush; log_operation_session_end analyze 0 0; exit 143' INT TERM
        for ((pe_n = 0; pe_n < ${#PE_PATHS[@]}; pe_n++)); do
            pe_p="${PE_PATHS[pe_n]}"
            pe_emit progress "$pe_p"
            if ! pe_file_gate "$pe_p"; then
                pe_result "$pe_p" skipped 0 "$PE_WHY"
                continue
            fi
            pe_now=$(mole_deletion_identity "$pe_p") || pe_now=""
            if [[ "$pe_now" != "${PE_IDS[pe_n]}" ]]; then
                pe_result "$pe_p" skipped 0 "Hat sich seit dem Einlesen geändert"
                continue
            fi
            pe_kb=$(get_path_size_kb "$pe_p") || pe_kb=0
            [[ "$pe_kb" =~ ^[0-9]+$ ]] || pe_kb=0
            pe_rc=0
            pe_check_cancel
            pe_fly "$pe_p" "$pe_kb"
            mole_delete "$pe_p" false "$pe_now" || pe_rc=$?
            [[ $pe_rc -lt 128 ]] || exit "$pe_rc"
            if [[ "$PE_MODE" == preview ]]; then
                if [[ $pe_rc -eq 0 ]]; then
                    pe_result "$pe_p" would "$((pe_kb * 1024))" ""
                else pe_result "$pe_p" skipped 0 "Mole schützt diese Datei"; fi
            elif [[ $pe_rc -eq 0 ]] && ! pe_exists "$pe_p"; then
                printf '%s\n' "$pe_kb" >> "$PE_REMOVED"
                pe_result "$pe_p" removed "$((pe_kb * 1024))" ""
            else
                pe_result "$pe_p" failed 0 "Konnte nicht in den Papierkorb gelegt werden"
            fi
        done
        log_operation_session_end analyze
        pe_emit end ok
        ;;

    # ------------------------------ Folders and files picked in the name search
    # The user chose each one by hand after a search by name, so Mole has no scan
    # to confirm it. These gates stand in for that. Everything goes to the Trash.
    # Identity: device:inode:mtime@start of the search@number of entries.
    trash-found)
        # shellcheck source=/dev/null
        source "$PE_ROOT/lib/core/common.sh"
        pe_no_admin
        pe_need mole_delete validate_path_for_deletion should_protect_path mole_deletion_identity \
            _mole_path_is_within_existing_root mole_ascii_lowercase is_path_whitelisted
        load_mole_whitelist || pe_die "Die Schutzliste ist nicht lesbar."
        # Without a list of their own, Mole's convenience defaults (such as model
        # folders) must not veto an explicit choice. Its safety entries still do.
        [[ -e "$HOME/.config/mole/whitelist" ]] || WHITELIST_PATTERNS=(${SAFETY_WHITELIST_PATTERNS[@]+"${SAFETY_WHITELIST_PATTERNS[@]}"})
        # Like Mole's uninstall: the name patterns of the automatic cleanup would keep
        # leftovers such as "Ollama" for ever, and any project called "network-tool".
        export MOLE_CURRENT_COMMAND=analyze MOLE_DELETE_MODE=trash MOLE_UNINSTALL_MODE=1
        pe_wrap_trash
        pe_wrap_session_end
        pe_home=$(cd -P "$HOME" && pwd -P)
        mole_ascii_lowercase pe_lhome "$pe_home"
        mole_ascii_lowercase pe_lroot "$PE_ROOT"

        pe_found_gate() { # sets PE_REAL and PE_WHY
            local p="$1" parent lp rel
            PE_WHY="Ungültiger Pfad"
            [[ "$p" == /* && "$p" != */ && "$p" != *//* && "$p" != *\\* && ! "$p" =~ [[:cntrl:]] && ! "$p" =~ (^|/)\.\.?(/|$) ]] || return 1
            PE_WHY="Nicht mehr da"
            [[ ! -L "$p" ]] && [[ -d "$p" || -f "$p" ]] || return 1
            parent=$(cd -P "${p%/*}/" 2> /dev/null && pwd -P) || return 1
            PE_REAL="$parent/${p##*/}"
            mole_ascii_lowercase lp "$PE_REAL"
            PE_WHY="Liegt nicht in deinem Benutzerordner"
            [[ "$lp" == "$pe_lhome"/?* ]] || return 1
            rel="${lp#"$pe_lhome"/}"
            PE_WHY="Liegt schon im Papierkorb"
            [[ "$rel" != .trash/* ]] || return 1
            PE_WHY="Gehört zu einer App. Entferne die ganze App"
            [[ "$rel" != *.app/* ]] || return 1
            PE_WHY="Das ist ein Standardordner von macOS"
            case "$rel" in
                .trash | applications | desktop | documents | downloads | library | movies | music | pictures | public | sites | \
                    .cache | .config | .local | .local/bin | .local/lib | .local/share | .local/state | \
                    .ssh | .ssh/* | .gnupg | .gnupg/* | .aws | .aws/* | .kube | .kube/* | .password-store | .password-store/* | \
                    .zsh* | .bash* | .profile | .gitconfig | .netrc | .cfusertextencoding) return 1 ;;
                library/*/*) ;;
                library/*) return 1 ;; # Caches, Containers, Preferences and so on
            esac
            PE_WHY="Gehört zu macOS oder enthält persönliche Daten"
            case "$rel" in
                library/*/com.apple.* | library/*/group.com.apple.* | library/*/*.com.apple.* | library/accounts/* | library/calendars/* | \
                    library/cloudstorage/* | library/contacts/* | library/cookies/* | library/keychains/* | library/mail/* | library/messages/* | \
                    "library/mobile documents/"* | library/photos/* | library/safari/* | \
                    "library/application support/"mobilesync* | "library/application support/"addressbook* | "library/application support/"callhistory* | \
                    "library/application support/"knowledge* | "library/application support/"clouddocs* | "library/application support/"icloud* | \
                    library/homekit/* | library/reminders/* | library/identityservices/* | library/passes/* | library/sharing/* | library/biome/* | \
                    library/suggestions/* | library/metadata/* | library/personalizationportrait/* | library/finance/* | library/trial/* | \
                    library/preferences/byhost | library/preferences/byhost/* | library/preferences/.globalpreferences* | \
                    library/*1password* | library/*agilebits* | library/*bitwarden* | library/*keepass* | library/*lastpass* | library/*dashlane* | \
                    *.photoslibrary | *.photoslibrary/* | *.musiclibrary | *.musiclibrary/* | *.tvlibrary | *.tvlibrary/*) return 1 ;;
            esac
            PE_WHY="Enthält Anmeldungen und Gesprächsverläufe"
            case "$rel" in .claude | .codex | .gemini | .grok) return 1 ;; esac
            PE_WHY="Darin liegt Purge selbst"
            [[ "$pe_lroot" != "$lp" && "$pe_lroot" != "$lp"/* ]] || return 1
            PE_WHY="Gehört einem anderen Benutzer"
            [[ -O "$p" ]] || return 1
            PE_WHY="Liegt auf einem anderen Laufwerk"
            [[ "$("$STAT_BSD" -f %d "$p")" == "$("$STAT_BSD" -f %d "$pe_home")" ]] || return 1
            PE_WHY="Mole schützt das"
            ! is_path_whitelisted "$p" && ! is_path_whitelisted "$PE_REAL" || return 1
            ! should_protect_path "$p" && ! should_protect_path "$PE_REAL" || return 1
            validate_path_for_deletion "$p" || return 1
            PE_WHY=""
        }
        # A program that works in the folder would write on inside the Trash, or
        # break. Not knowing counts as in use.
        pe_in_use() {
            local who rc=0
            PE_WHY="Es ließ sich nicht prüfen, ob gerade etwas darauf zugreift"
            # In the C locale every byte above 127 comes as \xNN, so names compare exactly.
            LC_ALL=C run_with_timeout 30 /usr/sbin/lsof -nP -w -u "$EUID" -Fpcn > "$PE_TMP/open" 2> /dev/null < /dev/null || rc=$?
            # lsof ends with 1 when a process went away meanwhile; its list is still whole.
            [[ $rc -le 1 && -s "$PE_TMP/open" ]] || return 0
            who=$(PE_REAL="$PE_REAL" LC_ALL=C /usr/bin/awk '
                BEGIN {
                    for (i = 128; i < 256; i++) hex[sprintf("%c", i)] = sprintf("\\x%02x", i)
                    s = ENVIRON["PE_REAL"]
                    for (i = 1; i <= length(s); i++) { c = substr(s, i, 1); d = d (c in hex ? hex[c] : c) }
                    c = ""
                }
                /^c/ { c = substr($0, 2) }
                /^n/ { n = substr($0, 2); if (n == d || index(n, d "/") == 1) { print c; exit } }' "$PE_TMP/open") || return 0
            [[ -n "$who" ]] || return 1
            PE_WHY="Wird gerade von „${who}“ benutzt. Beende das zuerst"
        }
        # Nothing in it may be newer than the search, and nothing may have come or
        # gone: a folder moved in keeps the old times of its files. Finder's
        # .DS_Store is no change, the search offers to show each folder in Finder.
        pe_tree_changed() { # path epoch entries; sets PE_WHY
            local stamp f n
            PE_WHY="Hat sich seit der Suche geändert. Suche noch einmal"
            [[ "$2" =~ ^[0-9]+$ && "$3" =~ ^[0-9]+$ ]] || return 0
            stamp=$(date -u -r "$2" '+%Y-%m-%d %H:%M:%S UTC') || return 0
            if ! run_with_timeout 120 /usr/bin/find -x "$1" ! -name .DS_Store -print0 > "$PE_TMP/tree" 2> /dev/null < /dev/null ||
                ! run_with_timeout 120 /usr/bin/find -x "$1" -newerct "$stamp" ! -name .DS_Store -print0 > "$PE_TMP/newer" 2> /dev/null < /dev/null; then
                PE_WHY="Teile davon sind nicht lesbar. Prüfe die Rechte oder gib Purge Festplattenvollzugriff"
                return 0
            fi
            n=$(LC_ALL=C /usr/bin/tr -dc '\0' < "$PE_TMP/tree" | /usr/bin/wc -c) || return 0
            [[ $((n)) -eq "$3" ]] || return 0
            while IFS= read -r -d '' f; do
                [[ -d "$f" && ! -L "$f" && -f "$f/.DS_Store" ]] || return 0
                [[ -n "$(/usr/bin/find "$f/.DS_Store" -newerct "$stamp" 2> /dev/null)" ]] || return 0
            done < "$PE_TMP/newer"
            return 1
        }
        pe_holds_library() { # photos and the like must not leave inside another folder
            local hit
            [[ -d "$1" ]] || return 1
            hit=$(run_with_timeout 60 /usr/bin/find -x "$1" -type d \( -iname '*.photoslibrary' -o -iname '*.musiclibrary' -o -iname '*.tvlibrary' \) -print -quit 2> /dev/null < /dev/null) || return 0
            [[ -n "$hit" ]]
        }
        log_operation_session_start analyze
        trap 'pe_flush; log_operation_session_end analyze 0 0; exit 143' INT TERM
        for ((pe_n = 0; pe_n < ${#PE_PATHS[@]}; pe_n++)); do
            pe_p="${PE_PATHS[pe_n]}"
            pe_id="${PE_IDS[pe_n]}"
            pe_emit progress "$pe_p"
            pe_check_cancel
            if ! pe_found_gate "$pe_p"; then
                pe_result "$pe_p" skipped 0 "$PE_WHY"
                continue
            fi
            pe_now=$(mole_deletion_identity "$pe_p") || pe_now=""
            IFS=@ read -r pe_was pe_since pe_count pe_more <<< "$pe_id"
            pe_same=false
            if [[ -n "$pe_now" && -n "$pe_count" && -z "$pe_more" ]]; then
                # .DS_Store touches a folder's own time, so there only the tree check counts.
                if [[ -d "$pe_p" ]]; then
                    [[ "${pe_now%:*}" == "${pe_was%:*}" ]] && pe_same=true
                else [[ "$pe_now" == "$pe_was" ]] && pe_same=true; fi
            fi
            PE_WHY="Hat sich seit der Suche geändert. Suche noch einmal"
            if [[ "$pe_same" != true ]] || pe_tree_changed "$pe_p" "$pe_since" "$pe_count"; then
                # The usual cause is a running program; naming it helps more.
                pe_why="$PE_WHY"
                [[ "$pe_same" == true ]] && pe_in_use && [[ "$PE_WHY" == Wird* ]] && pe_why="$PE_WHY"
                pe_result "$pe_p" skipped 0 "$pe_why"
                continue
            fi
            if pe_holds_library "$pe_p"; then
                pe_result "$pe_p" skipped 0 "Enthält eine Fotos-, Musik- oder TV-Mediathek"
                continue
            fi
            pe_kb=$(get_path_size_kb "$pe_p") || pe_kb=0
            [[ "$pe_kb" =~ ^[0-9]+$ ]] || pe_kb=0
            if pe_in_use; then # last, as close to the move as possible
                pe_result "$pe_p" skipped 0 "$PE_WHY"
                continue
            fi
            pe_rc=0
            pe_check_cancel
            pe_fly "$pe_p" "$pe_kb"
            mole_delete "$pe_p" false "$pe_now" || pe_rc=$?
            [[ $pe_rc -lt 128 ]] || exit "$pe_rc"
            if [[ "$PE_MODE" == preview ]]; then
                if [[ $pe_rc -eq 0 ]]; then
                    pe_result "$pe_p" would "$((pe_kb * 1024))" ""
                else pe_result "$pe_p" skipped 0 "Mole schützt das"; fi
            elif [[ $pe_rc -eq 0 ]] && ! pe_exists "$pe_p"; then
                printf '%s\n' "$pe_kb" >> "$PE_REMOVED"
                pe_result "$pe_p" removed "$((pe_kb * 1024))" ""
            else
                pe_result "$pe_p" failed 0 "Konnte nicht in den Papierkorb gelegt werden"
            fi
        done
        log_operation_session_end analyze
        pe_emit end ok
        ;;

    history)
        pe_json=$(/bin/bash "$PE_ROOT/bin/history.sh" --json --limit 200) || pe_die "Der Verlauf ist nicht lesbar."
        pe_emit json "$pe_json"
        pe_emit end ok
        ;;

    *) pe_die "Unbekannter Befehl." ;;
esac
