#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wchar.h>
#include "WindowsNative.h"

// Resolve the small C ABI directly so SwiftPM needs no generated import library.
// Keep the DLL private to the executable's directory, never the working directory.
static HMODULE updater;
static DWORD uiThread;
static volatile LONG canShutdown = 1;
typedef void (__cdecl *VoidFn)(void);
typedef void (__cdecl *StringFn)(const char *);
typedef int (__cdecl *PublicKeyFn)(const char *);
typedef void (__cdecl *DetailsFn)(const wchar_t *, const wchar_t *, const wchar_t *);
typedef void (__cdecl *SetIntFn)(int);
typedef int (__cdecl *GetIntFn)(void);
typedef int (__cdecl *CanShutdownFn)(void);
typedef int (__cdecl *InstallerFn)(const wchar_t *);
typedef void (__cdecl *SetCanShutdownFn)(CanShutdownFn);
typedef void (__cdecl *SetShutdownFn)(VoidFn);
typedef void (__cdecl *SetInstallerFn)(InstallerFn);
static VoidFn initialize, cleanup, check;
static SetIntFn setAutomatic;
static GetIntFn getAutomatic;
static BOOL periodicStarted;

uint32_t KokoroGetExecutablePath(uint16_t *path, uint32_t capacity, uint32_t *count) {
    if (!path || !capacity || !count) return ERROR_INVALID_PARAMETER;
    DWORD length = GetModuleFileNameW(NULL, (WCHAR *)path, capacity);
    if (!length) return GetLastError();
    if (length >= capacity) return ERROR_INSUFFICIENT_BUFFER;
    *count = length;
    return ERROR_SUCCESS;
}

static int __cdecl updaterCanShutdown(void) {
    return KokoroUpdateCanShutdown();
}

static void __cdecl updaterRequestShutdown(void) {
    // WinSparkle callbacks run on its worker thread. The UI thread performs the
    // ordinary workspace teardown after rechecking the latest draft state. A
    // draft may have been edited since WinSparkle first queried canShutdown.
    if (KokoroUpdateCanShutdown()) {
        PostThreadMessageW(uiThread, KOKORO_UPDATE_SHUTDOWN_MESSAGE, 0, 0);
    }
}

static int __cdecl runVerifiedInstaller(const wchar_t *installer) {
    // WinSparkle calls this only after download/signature verification. /DIR is
    // derived from the actual executable, so portable installs update in place.
    if (!KokoroUpdateCanShutdown()) return -1;
    WCHAR directory[32768];
    DWORD length = GetModuleFileNameW(NULL, directory, 32768);
    if (!installer || !*installer || !length || length >= 32768) return -1;
    WCHAR *separator = wcsrchr(directory, L'\\');
    if (!separator || separator == directory + 2) return -1;
    *separator = 0;
    // Quotes cannot appear in normal Windows filenames. Reject them defensively
    // instead of allowing additional command-line options to be injected.
    if (wcschr(installer, L'"') || wcschr(directory, L'"')) return -1;
    size_t capacity = wcslen(installer) + wcslen(directory) + 256;
    if (capacity > 32767) return -1;
    WCHAR *command = HeapAlloc(GetProcessHeap(), 0, capacity * sizeof(WCHAR));
    if (!command) return -1;
    int formatted = swprintf_s(command, capacity,
        L"\"%ls\" /SILENT /SP- /NORESTART /DIR=\"%ls\" /UPDATEPID=%lu",
        installer, directory, (unsigned long)GetCurrentProcessId());
    STARTUPINFOW startup = {0};
    startup.cb = sizeof(startup);
    PROCESS_INFORMATION process = {0};
    BOOL started = formatted >= 0 && KokoroUpdateCanShutdown() && CreateProcessW(installer, command, NULL, NULL,
        FALSE, 0, NULL, directory, &startup, &process);
    HeapFree(GetProcessHeap(), 0, command);
    if (!started) return -1;
    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
    return 1;
}

uint32_t KokoroInitializeUpdater(const char *appcastURL, const char *publicKey, const uint16_t *version) {
    if (!appcastURL || !publicKey || !version || !*version) return ERROR_INVALID_PARAMETER;
    if (updater) return ERROR_ALREADY_INITIALIZED;
    WCHAR path[32768];
    DWORD length = GetModuleFileNameW(NULL, path, 32768);
    if (!length || length >= 32768) return ERROR_BAD_PATHNAME;
    WCHAR *separator = wcsrchr(path, L'\\');
    if (!separator || wcscpy_s(separator + 1, 32768 - (separator + 1 - path), L"WinSparkle.dll")) return ERROR_BAD_PATHNAME;
    updater = LoadLibraryExW(path, NULL, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if (!updater) return GetLastError();
    initialize = (VoidFn)GetProcAddress(updater, "win_sparkle_init");
    cleanup = (VoidFn)GetProcAddress(updater, "win_sparkle_cleanup");
    check = (VoidFn)GetProcAddress(updater, "win_sparkle_check_update_with_ui");
    StringFn setURL = (StringFn)GetProcAddress(updater, "win_sparkle_set_appcast_url");
    PublicKeyFn setPublicKey = (PublicKeyFn)GetProcAddress(updater, "win_sparkle_set_eddsa_public_key");
    DetailsFn setDetails = (DetailsFn)GetProcAddress(updater, "win_sparkle_set_app_details");
    setAutomatic = (SetIntFn)GetProcAddress(updater, "win_sparkle_set_automatic_check_for_updates");
    getAutomatic = (GetIntFn)GetProcAddress(updater, "win_sparkle_get_automatic_check_for_updates");
    SetIntFn setInterval = (SetIntFn)GetProcAddress(updater, "win_sparkle_set_update_check_interval");
    SetCanShutdownFn setCanShutdown = (SetCanShutdownFn)GetProcAddress(updater, "win_sparkle_set_can_shutdown_callback");
    SetShutdownFn setShutdown = (SetShutdownFn)GetProcAddress(updater, "win_sparkle_set_shutdown_request_callback");
    SetInstallerFn setInstaller = (SetInstallerFn)GetProcAddress(updater, "win_sparkle_set_user_run_installer_callback");
    if (!initialize || !cleanup || !check || !setURL || !setPublicKey || !setDetails ||
        !setAutomatic || !getAutomatic || !setInterval || !setCanShutdown || !setShutdown || !setInstaller) {
        FreeLibrary(updater); updater = NULL; return ERROR_PROC_NOT_FOUND;
    }
    setDetails(L"mohemohe", L"Kokoro Desktop", (const WCHAR *)version);
    setURL(appcastURL);
    if (!setPublicKey(publicKey)) { FreeLibrary(updater); updater = NULL; return ERROR_INVALID_DATA; }
    uiThread = GetCurrentThreadId();
    setCanShutdown(updaterCanShutdown);
    setShutdown(updaterRequestShutdown);
    setInstaller(runVerifiedInstaller);
    setInterval(86400);
    // Enable checks on first launch, while preserving a later user opt-out.
    HKEY preferences;
    LSTATUS opened = RegOpenKeyExW(HKEY_CURRENT_USER,
        L"Software\\mohemohe\\Kokoro Desktop\\WinSparkle", 0, KEY_QUERY_VALUE, &preferences);
    if (opened == ERROR_FILE_NOT_FOUND) setAutomatic(1);
    else if (opened == ERROR_SUCCESS) {
        LSTATUS value = RegQueryValueExW(preferences, L"CheckForUpdates", NULL, NULL, NULL, NULL);
        RegCloseKey(preferences);
        if (value == ERROR_FILE_NOT_FOUND) setAutomatic(1);
    }
    periodicStarted = getAutomatic() != 0;
    initialize();
    return ERROR_SUCCESS;
}

void KokoroShutdownUpdater(void) {
    if (!updater) return;
    cleanup();
    // WinSparkle 0.9.4 cleanup shuts down its UI but not every worker thread.
    // Leave the DLL mapped until process exit, as with a normal import-library
    // integration, so an outstanding download/check cannot execute unloaded code.
    updater = NULL;
}
void KokoroCheckForUpdates(void) { if (updater) check(); }
int32_t KokoroAutomaticUpdateChecks(void) { return updater ? getAutomatic() : 0; }
void KokoroSetAutomaticUpdateChecks(int32_t enabled) {
    if (!updater) return;
    setAutomatic(enabled ? 1 : 0);
    if (enabled && !periodicStarted) {
        // init creates a periodic checker only when checks are enabled. Never
        // create a second periodic thread on later off/on toggles in this run.
        periodicStarted = TRUE;
        initialize();
    }
}
void KokoroSetUpdateCanShutdown(int32_t allowed) { InterlockedExchange(&canShutdown, allowed ? 1 : 0); }
int32_t KokoroUpdateCanShutdown(void) { return InterlockedCompareExchange(&canShutdown, 0, 0) != 0; }
