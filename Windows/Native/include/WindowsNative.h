#pragma once
#include <stdint.h>
#include <stddef.h>
int32_t KokoroInitializeRuntime(void);
void KokoroShutdownRuntime(void);
// AppWindow IconId for the shared icon embedded in the executable (HRESULT).
int32_t KokoroGetApplicationIconId(uint64_t *iconId);
// UTF-8 JSON stays in the current user's Windows Credential Manager.
uint32_t KokoroSaveCredential(const uint8_t *bytes, uint32_t count);
uint32_t KokoroLoadCredential(uint8_t *bytes, uint32_t capacity, uint32_t *count);
uint32_t KokoroDeleteCredential(void);
// UTF-16 double-NUL-terminated OPENFILENAME result. ERROR_CANCELLED is harmless.
uint32_t KokoroPickImages(uint16_t *paths, uint32_t capacity, uint32_t *count);
int32_t KokoroIsShiftPressed(void);
int32_t KokoroIsControlPressed(void);
int32_t KokoroIsIMEComposing(void);
// Minimum client size in device-independent points, for this thread's active window.
uint32_t KokoroSetMinimumWindowSize(int32_t width, int32_t height);
// Queries WM_GETMINMAXINFO and removes the current DPI-scaled nonclient frame.
uint32_t KokoroGetMinimumClientSize(int32_t *width, int32_t *height);
// Opens the Windows emoji panel only while this process owns foreground focus.
uint32_t KokoroShowEmojiPanel(void);
int32_t KokoroPumpMessages(void);
void KokoroWaitForMessages(uint32_t timeoutMilliseconds);
uint64_t KokoroMessagePumpCount(void);
double KokoroProcessCPUSeconds(void);
double KokoroThreadCPUSeconds(void);
// WinSparkle loads only beside this executable, validates EdDSA before installing.
uint32_t KokoroInitializeUpdater(const char *appcastURL, const char *publicKey, const uint16_t *version);
void KokoroShutdownUpdater(void);
void KokoroCheckForUpdates(void);
int32_t KokoroAutomaticUpdateChecks(void);
void KokoroSetAutomaticUpdateChecks(int32_t enabled);
void KokoroSetUpdateCanShutdown(int32_t allowed);
int32_t KokoroUpdateCanShutdown(void);
// Private thread message: unlike WM_QUIT, the UI pump rechecks draft safety.
enum { KOKORO_UPDATE_SHUTDOWN_MESSAGE = 0x84B0 };
uint32_t KokoroGetExecutablePath(uint16_t *path, uint32_t capacity, uint32_t *count);
