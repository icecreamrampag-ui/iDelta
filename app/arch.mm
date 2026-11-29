// Переключение глав DELTARUNE на iOS.
//
// game_change() на iOS ничего не делает (File_Execute в движке — пустая функция), поэтому:
//  1. GML пишет в Documents/idelta_next.txt номер главы (0 — меню выбора глав).
//  2. Этот код видит файл и через секунду закрывает приложение.
//  3. При следующем запуске, ещё до старта движка, файл читается и удаляется, и для вызовов
//     -[NSBundle bundlePath] из самого движка путь подменяется на DELTARUNE.app/cN. Движок берёт
//     данные из "<bundlePath>/games/game.ios" (см. iPad_Startup / sysGetFilePrePend), то есть
//     из DELTARUNE.app/cN/games/game.ios. UIKit и система по-прежнему видят настоящий путь.

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <WebKit/WebKit.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import <UserNotifications/UserNotifications.h>
#import <BackgroundTasks/BackgroundTasks.h>
#import <CommonCrypto/CommonDigest.h>
#include <zlib.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <sys/utsname.h>
#include <fcntl.h>

// Состояние ввода внутри движка GameMaker (IO_Main.o / EAGLView.o, LTS 2022.0.3):
//  _IO_myKeyDown[256] — «сырые» клавиши; из них IO_Update каждый кадр делает keyboard_check/_pressed/_released
//  g_MousePosX/Y[10]  — позиции касаний/мыши по устройствам (int), их читают device_mouse_raw_x/y
extern unsigned char _IO_myKeyDown[256];
extern int g_MousePosX[10];
extern int g_MousePosY[10];

// Мост для внешней мыши в GML (touch_mouse.gml): мышь пишет позицию в устройство 9,
// а кнопки и факт подключения — в неиспользуемые игрой коды клавиш
enum { IDELTA_MOUSE_DEVICE = 9, IDELTA_KEY_MOUSE_PRESENT = 249, IDELTA_KEY_MOUSE_LEFT = 250, IDELTA_KEY_MOUSE_RIGHT = 251 };
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdlib.h>
#include <spawn.h>
#include <signal.h>
#include <unistd.h>
#include <crt_externs.h>
#include <sys/resource.h>
#include <fcntl.h>

extern char **environ;

void minimalfunction()
{
}

static NSString *s_overridePath = nil;
static NSBundle *s_mainBundle = nil;
static IMP s_origBundlePath = NULL;
static NSString *idelta_netError(NSError *err);   // понятный текст сетевой ошибки (ниже)
static const struct mach_header *s_mainHeader = NULL;

// Вид сборки для сервера обновлений: public (iDelta), private (iDelta debug), xp (iDelta XP)
static NSString *idelta_buildKind(void)
{
    if ([[NSFileManager defaultManager] fileExistsAtPath:[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"idelta_xp.txt"]])
        return @"xp";
    // по ключу обновлений, а не по идентификатору: AltStore/SideStore/Sideloadly при установке меняют идентификатор
    // приложения (дописывают свой суффикс), а ключ есть только в личной сборке (кладёт pack_ipa.py)
    NSString *key = [NSString stringWithContentsOfFile:[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"idelta_update_key.txt"] encoding:NSUTF8StringEncoding error:nil];
    return key.length > 0 ? @"private" : @"public";
}

static NSString *idelta_documents(void)
{
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

static NSString *idelta_requestFile(void)
{
    return [idelta_documents() stringByAppendingPathComponent:@"idelta_next.txt"];
}

// Скачанная игра (публичная версия без файлов игры внутри приложения): Documents/iDelta_game
// с той же раскладкой, что в приложении: games/ (меню, музыка), cN/games/ (главы)
static BOOL s_gameInstalled = NO;

static NSString *idelta_gameRoot(void)
{
    return [idelta_documents() stringByAppendingPathComponent:@"iDelta_game"];
}

static NSDictionary *idelta_savedSteam(void);  // сохранённый вход Steam (ниже, у установки игры)
static BOOL idelta_gameDownloaded(void);
static NSString *idelta_translationName(void);
static NSArray *idelta_translationList(void);
static BOOL idelta_installing(void);   // идёт установка игры (фоновая загрузка) — ниже
static BOOL idelta_vcdiff(NSString *srcPath, NSString *patchPath, NSString *outPath, NSString **error);
static NSArray *idelta_variantList(void);
static NSString *idelta_installId(void);
static NSString *idelta_deviceModel(void);
static BOOL idelta_autoBackupOn(void);

// Версия скачанной игры (manifest.json после установки); у игры внутри приложения — пусто
// Игра поставлена из своих файлов Steam (manifest.json: source = own)
static BOOL idelta_ownFilesInstall(void)
{
    NSData *d = [NSData dataWithContentsOfFile:[idelta_gameRoot() stringByAppendingPathComponent:@"manifest.json"]];
    NSDictionary *m = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return [m isKindOfClass:[NSDictionary class]] && [m[@"source"] isEqual:@"own"];
}

static NSString *idelta_installedGameVersion(void)
{
    NSData *d = [NSData dataWithContentsOfFile:[idelta_gameRoot() stringByAppendingPathComponent:@"manifest.json"]];
    NSDictionary *m = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    id v = [m isKindOfClass:[NSDictionary class]] ? m[@"version"] : nil;
    if ([v isKindOfClass:[NSString class]] && [v length] > 0)
        return v;
    // игра скачана старой версией лаунчера (без номера) — считаем её v0, чтобы предложить обновление
    return idelta_gameDownloaded() ? @"v0" : @"";
}

static BOOL idelta_gameDownloaded(void)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    return [fm fileExistsAtPath:[idelta_gameRoot() stringByAppendingPathComponent:@"games/game.ios"]]
        && [fm fileExistsAtPath:[idelta_gameRoot() stringByAppendingPathComponent:@"idelta_installed.txt"]];
}

// Диагностика: Documents/idelta_native_log.txt (виден в «Файлах» и Filza)
static void idelta_log(NSString *fmt, ...)
{
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
    NSString *path = [idelta_documents() stringByAppendingPathComponent:@"idelta_native_log.txt"];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
    if (h == nil)
    {
        [line writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [h seekToEndOfFile];
    [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [h closeFile];
}

static int s_bundlePathCalls = 0;
static int s_xpStartupCalls = 0;       // iDelta XP: обращения движка к bundlePath после сброса игры (признак нового старта)

static NSString *idelta_bundlePath(id self, SEL _cmd)
{
    NSString *orig = ((NSString *(*)(id, SEL))s_origBundlePath)(self, _cmd);
    if (s_overridePath != nil && self == s_mainBundle)
    {
        // Подменяем только для кода движка (он статически слинкован в основной бинарник)
        Dl_info info;
        void *ret = __builtin_return_address(0);
        BOOL fromMain = dladdr(ret, &info) && info.dli_fbase == (void *)s_mainHeader;
        if (s_bundlePathCalls < 20)
            idelta_log(@"bundlePath call #%d from %s -> %@", s_bundlePathCalls, info.dli_fname ? info.dli_fname : "?",
                       fromMain ? s_overridePath : orig);
        s_bundlePathCalls++;
        if (fromMain)
        {
            s_xpStartupCalls++;
            return s_overridePath;
        }
    }
    return orig;
}

static void idelta_forceSpeaker(NSString *why);

// Глава 4: секретный бой слушает микрофон (audio_start_recording). Спрашиваем разрешение и
// переводим аудиосессию в «воспроизведение + запись», звук при этом остаётся в динамике
static void idelta_enableMicrophone(void)
{
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session requestRecordPermission:^(BOOL granted) {
        idelta_log(@"microphone permission: %@", granted ? @"granted" : @"denied");
        if (!granted)
            return;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSError *err = nil;
            [session setCategory:AVAudioSessionCategoryPlayAndRecord
                            mode:AVAudioSessionModeDefault
                         options:AVAudioSessionCategoryOptionDefaultToSpeaker | AVAudioSessionCategoryOptionAllowBluetooth
                           error:&err];
            [session setActive:YES error:nil];
            idelta_log(@"audio session PlayAndRecord: %@", err ? idelta_netError(err) : @"ok");
            idelta_forceSpeaker(@"mic enabled");
        });
    }];
}

// В режиме «воспроизведение + запись» iOS по умолчанию выводит звук в разговорный динамик (тихо).
// Движок, начиная запись с микрофона, сам перенастраивает аудиосессию, поэтому один раз выставить
// DefaultToSpeaker мало: следим за маршрутом и каждый раз возвращаем звук на основной динамик
// Выбор в игре (кнопка микрофона): 0 — основной динамик, 1 — разговорный. Пишется в idelta_audio.txt
static int idelta_outputChoice(void)
{
    NSString *path = [idelta_documents() stringByAppendingPathComponent:@"idelta_audio.txt"];
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    return (s != nil && [s intValue] == 1) ? 1 : 0;
}

static int s_appliedChoice = -1;

static void idelta_forceSpeaker(NSString *why)
{
    AVAudioSession *session = [AVAudioSession sharedInstance];
    if (![session.category isEqualToString:AVAudioSessionCategoryPlayAndRecord])
        return;
    int choice = idelta_outputChoice();
    if (choice == 1)
    {
        // Разговорный динамик: снимаем принудительный вывод на основной
        if (s_appliedChoice != 1)
        {
            [session overrideOutputAudioPort:AVAudioSessionPortOverrideNone error:nil];
            idelta_log(@"output: earpiece (%@)", why);
            s_appliedChoice = 1;
        }
        return;
    }
    s_appliedChoice = 0;
    for (AVAudioSessionPortDescription *port in session.currentRoute.outputs)
    {
        if ([port.portType isEqualToString:AVAudioSessionPortBuiltInReceiver])
        {
            NSError *err = nil;
            [session overrideOutputAudioPort:AVAudioSessionPortOverrideSpeaker error:&err];
            idelta_log(@"speaker override (%@): %@", why, err ? idelta_netError(err) : @"ok");
            return;
        }
    }
}

static void idelta_watchAudioRoute(void)
{
    [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioSessionRouteChangeNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        idelta_forceSpeaker(@"route change");
    }];
    // Подстраховка: смена категории не всегда сопровождается уведомлением
    [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        idelta_forceSpeaker(@"timer");
    }];
}

// Мультитач: без multipleTouchEnabled iOS отдаёт только одно касание — нельзя держать джойстик
// и жать кнопку одновременно. Движок создаёт свой экран не сразу, поэтому включаем периодически
static int idelta_enableMultitouch(UIView *view)
{
    int changed = 0;
    if (!view.multipleTouchEnabled)
    {
        view.multipleTouchEnabled = YES;
        changed++;
    }
    // Распознаватели жестов не должны придерживать касания (иначе быстрые тапы теряются)
    for (UIGestureRecognizer *g in view.gestureRecognizers)
    {
        if (g.delaysTouchesBegan || g.delaysTouchesEnded || g.cancelsTouchesInView)
        {
            g.delaysTouchesBegan = NO;
            g.delaysTouchesEnded = NO;
            g.cancelsTouchesInView = NO;
            changed++;
        }
    }
    for (UIView *sub in view.subviews)
        changed += idelta_enableMultitouch(sub);
    return changed;
}

// Касания у краёв экрана iOS придерживает (~0.3 с), пока не поймёт, что это не свайп Пункта
// управления/уведомлений, — отсюда «не больше 3 нажатий в секунду» на кнопках у края.
// Просим систему уступать края игре, как делают игры: системный жест тогда со второго свайпа
static UIRectEdge idelta_deferAllEdges(id self, SEL _cmd) { return UIRectEdgeAll; }
static BOOL idelta_yes(id self, SEL _cmd) { return YES; }

static void idelta_deferSystemGestures(UIViewController *vc)
{
    if (vc == nil)
        return;
    Class cls = [vc class];
    static NSMutableSet *patched = nil;
    if (patched == nil)
        patched = [NSMutableSet new];
    NSString *name = NSStringFromClass(cls);
    if (![patched containsObject:name])
    {
        [patched addObject:name];
        SEL edges = @selector(preferredScreenEdgesDeferringSystemGestures);
        Method m = class_getInstanceMethod(cls, edges);
        if (!class_addMethod(cls, edges, (IMP)idelta_deferAllEdges, method_getTypeEncoding(m)))
            method_setImplementation(class_getInstanceMethod(cls, edges), (IMP)idelta_deferAllEdges);
        SEL home = @selector(prefersHomeIndicatorAutoHidden);
        Method mh = class_getInstanceMethod(cls, home);
        if (!class_addMethod(cls, home, (IMP)idelta_yes, method_getTypeEncoding(mh)))
            method_setImplementation(class_getInstanceMethod(cls, home), (IMP)idelta_yes);
        idelta_log(@"system gestures deferred for %@", name);
    }
    [vc setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
    [vc setNeedsUpdateOfHomeIndicatorAutoHidden];
    for (UIViewController *child in vc.childViewControllers)
        idelta_deferSystemGestures(child);
    idelta_deferSystemGestures(vc.presentedViewController);
}

static void idelta_watchMultitouch(void)
{
    [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        int changed = 0;
        for (UIWindow *window in [UIApplication sharedApplication].windows)
        {
            changed += idelta_enableMultitouch(window);
            idelta_deferSystemGestures(window.rootViewController);
        }
        if (changed > 0)
            idelta_log(@"touch setup changed on %d view(s)/recognizer(s)", changed);
    }];
}

// ---- Внешняя клавиатура (GCKeyboard, iOS 14+) ----

// Код HID (GCKeyCode) -> код клавиши GameMaker (как на Windows: vk_*, ord("A") и т.п.)
static int idelta_vkForHID(NSInteger hid)
{
    if (hid >= 0x04 && hid <= 0x1D) return 'A' + (int)(hid - 0x04);          // A..Z
    if (hid >= 0x1E && hid <= 0x26) return '1' + (int)(hid - 0x1E);          // 1..9
    if (hid == 0x27) return '0';
    if (hid >= 0x3A && hid <= 0x45) return 112 + (int)(hid - 0x3A);          // F1..F12
    if (hid >= 0x59 && hid <= 0x61) return 97 + (int)(hid - 0x59);           // numpad 1..9
    switch (hid)
    {
        case 0x28: return 13;   // Enter
        case 0x58: return 13;   // numpad Enter
        case 0x29: return 27;   // Esc
        case 0x2A: return 8;    // Backspace
        case 0x2B: return 9;    // Tab
        case 0x2C: return 32;   // Space
        case 0x62: return 96;   // numpad 0
        case 0x4F: return 39;   // вправо
        case 0x50: return 37;   // влево
        case 0x51: return 40;   // вниз
        case 0x52: return 38;   // вверх
        case 0x4A: return 36;   // Home
        case 0x4D: return 35;   // End
        case 0x4B: return 33;   // Page Up
        case 0x4E: return 34;   // Page Down
        case 0x49: return 45;   // Insert
        case 0x4C: return 46;   // Delete
        case 0xE0: return 162;  // левый Ctrl
        case 0xE4: return 163;  // правый Ctrl
        case 0xE1: return 160;  // левый Shift
        case 0xE5: return 161;  // правый Shift
        case 0xE2: return 164;  // левый Alt
        case 0xE6: return 165;  // правый Alt
    }
    return 0;
}

static void idelta_setKey(int vk, BOOL down)
{
    if (vk <= 0 || vk > 255)
        return;
    _IO_myKeyDown[vk] = down ? 1 : 0;
    // общие vk_shift / vk_control / vk_alt (16/17/18) — как их видит Windows
    if (vk == 160 || vk == 161) _IO_myKeyDown[16] = (_IO_myKeyDown[160] || _IO_myKeyDown[161]) ? 1 : 0;
    if (vk == 162 || vk == 163) _IO_myKeyDown[17] = (_IO_myKeyDown[162] || _IO_myKeyDown[163]) ? 1 : 0;
    if (vk == 164 || vk == 165) _IO_myKeyDown[18] = (_IO_myKeyDown[164] || _IO_myKeyDown[165]) ? 1 : 0;
}

static void idelta_attachKeyboard(GCKeyboard *keyboard) API_AVAILABLE(ios(14.0))
{
    keyboard.keyboardInput.keyChangedHandler = ^(GCKeyboardInput *input, GCControllerButtonInput *key, GCKeyCode keyCode, BOOL pressed) {
        idelta_setKey(idelta_vkForHID((NSInteger)keyCode), pressed);
    };
    idelta_log(@"external keyboard connected");
}

// ---- Внешняя мышь (GCMouse, iOS 14+) ----

static float s_mouseX = -1, s_mouseY = -1;

static void idelta_attachMouse(GCMouse *mouse) API_AVAILABLE(ios(14.0))
{
    CGSize px = [UIScreen mainScreen].nativeBounds.size;  // пиксели в портретной ориентации
    float w = MAX(px.width, px.height), h = MIN(px.width, px.height);  // игра всегда горизонтальная
    if (s_mouseX < 0)
    {
        s_mouseX = w / 2;
        s_mouseY = h / 2;
    }
    g_MousePosX[IDELTA_MOUSE_DEVICE] = (int)s_mouseX;
    g_MousePosY[IDELTA_MOUSE_DEVICE] = (int)s_mouseY;
    _IO_myKeyDown[IDELTA_KEY_MOUSE_PRESENT] = 1;
    float speed = (float)[UIScreen mainScreen].nativeScale;
    mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput *input, float dx, float dy) {
        s_mouseX = MAX(0, MIN(w - 1, s_mouseX + dx * speed));
        s_mouseY = MAX(0, MIN(h - 1, s_mouseY - dy * speed));  // у GCMouse ось Y вверх
        g_MousePosX[IDELTA_MOUSE_DEVICE] = (int)s_mouseX;
        g_MousePosY[IDELTA_MOUSE_DEVICE] = (int)s_mouseY;
    };
    mouse.mouseInput.leftButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL pressed) {
        _IO_myKeyDown[IDELTA_KEY_MOUSE_LEFT] = pressed ? 1 : 0;
    };
    mouse.mouseInput.rightButton.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL pressed) {
        _IO_myKeyDown[IDELTA_KEY_MOUSE_RIGHT] = pressed ? 1 : 0;
    };
    idelta_log(@"external mouse connected (%.0fx%.0f px)", w, h);
}

static void idelta_watchKeyboardAndMouse(void)
{
    if (@available(iOS 14.0, *))
    {
        if (GCKeyboard.coalescedKeyboard != nil)
            idelta_attachKeyboard(GCKeyboard.coalescedKeyboard);
        for (GCMouse *m in GCMouse.mice)
            idelta_attachMouse(m);
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:GCKeyboardDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
            idelta_attachKeyboard((GCKeyboard *)n.object);
        }];
        [nc addObserverForName:GCKeyboardDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
            for (int k = 0; k < 249; k++)
                _IO_myKeyDown[k] = 0;  // не оставляем клавиши «залипшими»
            idelta_log(@"external keyboard disconnected");
        }];
        [nc addObserverForName:GCMouseDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
            idelta_attachMouse((GCMouse *)n.object);
        }];
        [nc addObserverForName:GCMouseDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
            if (GCMouse.mice.count == 0)
            {
                _IO_myKeyDown[IDELTA_KEY_MOUSE_PRESENT] = 0;
                _IO_myKeyDown[IDELTA_KEY_MOUSE_LEFT] = 0;
                _IO_myKeyDown[IDELTA_KEY_MOUSE_RIGHT] = 0;
            }
            idelta_log(@"external mouse disconnected");
        }];
    }
}

// ---- Геймпад как курсор: тачпад DualSense и левый стик ----
// Пока подключён геймпад (и он включён в «Настройках порта»), курсор — та же «внешняя мышь» (клавиша 249,
// устройство 9): палец по тачпаду DualSense двигает курсор, нажатие на тачпад — левый клик; правый стик тоже
// двигает курсор. Игра по-прежнему видит стик как стик — сердечко рисуется, только когда игра читает мышь

static BOOL s_padEnabled = YES;     // Documents/idelta_gamepad.txt: "вкл чувствительность_стика чувствительность_тачпада"
static float s_stickSens = 1, s_tpSens = 1;
static BOOL s_padCursor = NO;       // сейчас курсор ведёт геймпад
static float s_tpLastX = 0, s_tpLastY = 0;
static BOOL s_tpTouching = NO;

static void idelta_mouseScreen(float *w, float *h)
{
    CGSize px = [UIScreen mainScreen].nativeBounds.size;  // пиксели в портретной ориентации
    *w = MAX(px.width, px.height);
    *h = MIN(px.width, px.height);
}

static void idelta_moveCursor(float dx, float dy)
{
    float w, h;
    idelta_mouseScreen(&w, &h);
    if (s_mouseX < 0)
    {
        s_mouseX = w / 2;
        s_mouseY = h / 2;
    }
    s_mouseX = MAX(0, MIN(w - 1, s_mouseX + dx));
    s_mouseY = MAX(0, MIN(h - 1, s_mouseY + dy));
    g_MousePosX[IDELTA_MOUSE_DEVICE] = (int)s_mouseX;
    g_MousePosY[IDELTA_MOUSE_DEVICE] = (int)s_mouseY;
}

static void idelta_padCursorTick(void)
{
    GCExtendedGamepad *pad = nil;
    if (s_padEnabled)
    {
        for (GCController *c in [GCController controllers])
        {
            if (c.extendedGamepad != nil)
            {
                pad = c.extendedGamepad;
                break;
            }
        }
    }
    BOOL mouseConnected = NO;
    if (@available(iOS 14.0, *))
        mouseConnected = GCMouse.mice.count > 0;
    if (pad == nil)
    {
        if (s_padCursor && !mouseConnected)
        {
            _IO_myKeyDown[IDELTA_KEY_MOUSE_PRESENT] = 0;
            _IO_myKeyDown[IDELTA_KEY_MOUSE_LEFT] = 0;
        }
        s_padCursor = NO;
        s_tpTouching = NO;
        return;
    }
    if (!s_padCursor)
    {
        s_padCursor = YES;
        idelta_moveCursor(0, 0);
        idelta_log(@"gamepad cursor on: %@", NSStringFromClass([pad class]));
    }
    _IO_myKeyDown[IDELTA_KEY_MOUSE_PRESENT] = 1;
    float w, h;
    idelta_mouseScreen(&w, &h);

    // правый стик (левым в игре ходят): мёртвая зона, скорость растёт к краю (полный наклон — ~весь экран за секунду)
    float sx = pad.rightThumbstick.xAxis.value, sy = pad.rightThumbstick.yAxis.value;
    float mag = hypotf(sx, sy);
    if (mag > 0.2f)
    {
        float k = (mag - 0.2f) / 0.8f;
        float speed = h * 1.2f * s_stickSens * k * k / 60.0f / mag;
        idelta_moveCursor(sx * speed, -sy * speed);  // у стика ось Y вверх
    }

    // тачпад DualSense (iOS 14.5+): относительное движение пальца, как на ноутбуке
    BOOL click = NO;
    if (@available(iOS 14.5, *))
    {
        if ([pad isKindOfClass:[GCDualSenseGamepad class]])
        {
            GCDualSenseGamepad *ds = (GCDualSenseGamepad *)pad;
            float tx = ds.touchpadPrimary.xAxis.value, ty = ds.touchpadPrimary.yAxis.value;
            BOOL touching = (tx != 0 || ty != 0);
            if (touching && s_tpTouching)
                idelta_moveCursor((tx - s_tpLastX) * w * 0.45f * s_tpSens, -(ty - s_tpLastY) * h * 0.6f * s_tpSens);
            s_tpTouching = touching;
            s_tpLastX = tx;
            s_tpLastY = ty;
            click = ds.touchpadButton.isPressed;
        }
    }
    if (!mouseConnected)
        _IO_myKeyDown[IDELTA_KEY_MOUSE_LEFT] = click ? 1 : 0;
}

// ---- «Ещё функции»: вибрация, заряд, скриншот в «Фото», экспорт/импорт сохранений ----

static BOOL s_hapticsOn = NO;
static UIImpactFeedbackGenerator *s_haptic = nil;

static void idelta_haptic(void)
{
    if (!s_hapticsOn)
        return;
    if (s_haptic == nil)
        s_haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];  // MRC: живёт всегда
    [s_haptic impactOccurred];
    [s_haptic prepare];
}

static BOOL idelta_readFlag(NSString *name, BOOL def)
{
    NSString *s = [NSString stringWithContentsOfFile:[idelta_documents() stringByAppendingPathComponent:name] encoding:NSUTF8StringEncoding error:nil];
    return s != nil ? [s intValue] == 1 : def;
}

static void idelta_writeBattery(void)
{
    UIDevice *dev = [UIDevice currentDevice];
    dev.batteryMonitoringEnabled = YES;
    float level = dev.batteryLevel;
    BOOL charging = dev.batteryState == UIDeviceBatteryStateCharging || dev.batteryState == UIDeviceBatteryStateFull;
    NSString *s = [NSString stringWithFormat:@"%d\n%d\n", level < 0 ? -1 : (int)lroundf(level * 100), charging ? 1 : 0];
    [s writeToFile:[idelta_documents() stringByAppendingPathComponent:@"idelta_battery.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// Кадр игры из GML (idelta_shot.png) -> «Фото», пиксели увеличены без размытия
static void idelta_saveScreenshot(void)
{
    NSString *path = [idelta_documents() stringByAppendingPathComponent:@"idelta_shot.png"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path])
        return;
    UIImage *img = [UIImage imageWithContentsOfFile:path];
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    if (img == nil)
        return;
    int k = img.size.width <= 1000 ? 3 : 1;
    CGSize size = CGSizeMake(img.size.width * k, img.size.height * k);
    UIGraphicsBeginImageContextWithOptions(size, YES, 1);
    CGContextSetInterpolationQuality(UIGraphicsGetCurrentContext(), kCGInterpolationNone);
    [img drawInRect:CGRectMake(0, 0, size.width, size.height)];
    UIImage *big = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    UIImageWriteToSavedPhotosAlbum(big ?: img, nil, nil, NULL);
    idelta_log(@"screenshot -> Photos %.0fx%.0f", size.width, size.height);
}

// Сохранения Deltarune — файлы в корне Documents без расширения или .ini (filech1_0, dr.ini, ...);
// свои файлы порта (idelta_*, tc_*, ios_*) не трогаем
static BOOL idelta_isSaveFile(NSString *name)
{
    if ([name hasPrefix:@"idelta_"] || [name hasPrefix:@"tc_"] || [name hasPrefix:@"ios_"] || [name hasPrefix:@"."])
        return NO;
    NSString *ext = name.pathExtension.lowercaseString;
    return ext.length == 0 || [ext isEqualToString:@"ini"];
}

static int idelta_copySaves(NSString *from, NSString *to)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    int n = 0;
    for (NSString *name in [fm contentsOfDirectoryAtPath:from error:nil])
    {
        NSString *src = [from stringByAppendingPathComponent:name];
        BOOL dir = NO;
        if (![fm fileExistsAtPath:src isDirectory:&dir] || dir || !idelta_isSaveFile(name))
            continue;
        NSString *dst = [to stringByAppendingPathComponent:name];
        [fm removeItemAtPath:dst error:nil];
        if ([fm copyItemAtPath:src toPath:dst error:nil])
            n++;
    }
    return n;
}

static void idelta_handleSavesCommand(void)
{
    NSString *docs = idelta_documents();
    NSString *cmdPath = [docs stringByAppendingPathComponent:@"idelta_saves_cmd.txt"];
    NSString *cmd = [NSString stringWithContentsOfFile:cmdPath encoding:NSUTF8StringEncoding error:nil];
    if (cmd == nil)
        return;
    [[NSFileManager defaultManager] removeItemAtPath:cmdPath error:nil];
    NSString *folder = [docs stringByAppendingPathComponent:@"iDelta_saves"];
    BOOL isExport = [cmd rangeOfString:@"export"].location != NSNotFound;
    int n = isExport ? idelta_copySaves(docs, folder) : idelta_copySaves(folder, docs);
    NSString *res = [NSString stringWithFormat:@"%@ %d", isExport ? @"export" : @"import", n];
    [res writeToFile:[docs stringByAppendingPathComponent:@"idelta_saves_result.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    idelta_log(@"saves %@", res);
}

// Пауза при сворачивании (выключена по умолчанию, idelta_pause.txt): при уходе приложения в фон / шторке /
// звонке держим «нажатой» клавишу 252 — GML глушит звук (touch_extras.gml), — и через 0.2 с останавливаем
// кадры движка (-[EAGLView stopAnimation]); при возврате запускаем кадры и отпускаем клавишу
enum { IDELTA_KEY_BACKGROUND = 252 };
static BOOL s_launcherVisible = NO;  // открыт лаунчер (см. ниже) — звук игры не возвращаем
static UIView *s_engineView = nil;  // вид движка (EAGLView), находит idelta_engineView; живёт всё время работы
static UIView *idelta_engineView(UIView *root);
static BOOL s_pauseOn = NO;
static BOOL s_pausedByUs = NO;

static void idelta_watchPause(void)
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        if (!s_pauseOn)
            return;
        UIWindow *win = [UIApplication sharedApplication].keyWindow;
        if (s_engineView == nil && win != nil)
            idelta_engineView(win);
        if (s_engineView == nil)
            return;
        _IO_myKeyDown[IDELTA_KEY_BACKGROUND] = 1;
        s_pausedByUs = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (s_pausedByUs && [s_engineView respondsToSelector:@selector(stopAnimation)])
                [s_engineView performSelector:@selector(stopAnimation)];
            idelta_log(@"paused (app inactive)");
        });
    }];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        if (!s_pausedByUs)
            return;
        s_pausedByUs = NO;
        BOOL animating = NO;
        if ([s_engineView respondsToSelector:@selector(isAnimating)])
            animating = ((BOOL (*)(id, SEL))objc_msgSend)(s_engineView, @selector(isAnimating));
        if (!animating && [s_engineView respondsToSelector:@selector(startAnimation)])
            [s_engineView performSelector:@selector(startAnimation)];
        // отпускаем «клавишу» чуть позже, чтобы GML успел увидеть её отпускание уже на идущих кадрах
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!s_launcherVisible)
                _IO_myKeyDown[IDELTA_KEY_BACKGROUND] = 0;
        });
        idelta_log(@"resumed (was animating: %d)", animating);
    }];
}

// Безопасная зона экрана (вырез / Dynamic Island / полоска «домой» на iPhone X и новее): доли ширины и высоты
// "left top right bottom" в Documents/idelta_safearea.txt — GML отодвигает от них кнопки (touch_beginstep.gml)
static void idelta_writeSafeArea(void)
{
    static NSString *last = nil;
    UIWindow *win = [UIApplication sharedApplication].keyWindow;
    if (win == nil || win.bounds.size.width <= 0 || win.bounds.size.height <= 0)
        return;
    UIEdgeInsets in = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *))
        in = win.safeAreaInsets;
    CGSize s = win.bounds.size;
    NSString *line = [NSString stringWithFormat:@"%.4f %.4f %.4f %.4f", in.left / s.width, in.top / s.height, in.right / s.width, in.bottom / s.height];
    if (last != nil && [line isEqualToString:last])
        return;
    [last release];
    last = [line copy];
    [line writeToFile:[idelta_documents() stringByAppendingPathComponent:@"idelta_safearea.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    idelta_log(@"safe area: %@ (screen %.0fx%.0f pt)", line, s.width, s.height);
}

// ---- Лаунчер: минималистичный экран «Играть / Настройки» при обычном запуске приложения ----
// Страница launcher.html лежит в бандле (кладёт pack_ipa.py) и показывается в WKWebView поверх движка.
// Пока он открыт, кадры движка остановлены (игра не грузится и молчит). Настройки из лаунчера пишем
// туда же, откуда их читает игра: tc_layout.txt (строки, см. tcl_save в touch_layout.gml) и idelta_lang.txt

static CFTimeInterval s_launcherMuteUntil = 0;  // до этого момента кадры ещё идут — игра успевает заглушить звук

// Пока открыт лаунчер, движок не рисует ни одного кадра: -[EAGLView drawView:] (его зовёт таймер кадров) просто
// пропускаем. Игра стартует из отрисовки кадра (-[ES2Renderer renderTheScene] -> iPad_Startup), поэтому до «Играть»
// она даже не начинает грузиться: не тратит батарею, молчит и не падает, если файлов игры ещё нет.
// При возврате через «Выйти» ещё ~0.3 с кадры идут — игра успевает заглушить музыку
static IMP s_origDrawView = NULL;

// ---- iDelta XP (эксперимент): смена главы без перезапуска приложения ----
// Движок сам умеет перезапускать игру внутри приложения: если после кадра Run_Running == false, рендерер
// вызывает iOSCleanUpForRestart (Run_EndGame, EndOfGame, Quit — выгрузка всех подсистем, RunGame) и дальше
// снова идёт через iPad_Startup, который берёт файл игры из <bundlePath>/games/game.ios. Значит, достаточно
// подменить bundlePath на папку новой главы и сбросить Run_Running. Если движок сам не стартует заново,
// через ~1.5 с вызываем iPad_Startup вручную — как рендерер при первом запуске. Всё подробно пишется в лог
extern bool Run_Running;
extern int g_EngineState;
extern bool g_FirstRun;
extern "C" void iPad_Startup(void);

static BOOL s_xp = NO;                 // эта сборка — iDelta XP
static int s_xpPhase = 0;              // 0 — ничего, 1 — ждём кадра для сброса, 2 — ждём перезапуска, 3 — следим после старта
static int s_xpFrames = 0;
static int s_xpLastState = -1;

static void idelta_xpFrame(BOOL before)
{
    if (s_xpPhase == 0)
        return;
    if (g_EngineState != s_xpLastState)
    {
        idelta_log(@"xp: frame %d %@ engine state %d -> %d, Run_Running=%d, bundlePath calls=%d", s_xpFrames, before ? @"before" : @"after",
                   s_xpLastState, g_EngineState, Run_Running, s_xpStartupCalls);
        s_xpLastState = g_EngineState;
    }
    if (!before)
        return;
    s_xpFrames++;
    if (s_xpPhase == 1)
    {
        idelta_log(@"xp: stopping game (Run_Running %d -> 0), state %d", Run_Running, g_EngineState);
        Run_Running = false;
        s_xpPhase = 2;
        s_xpFrames = 0;
        s_xpStartupCalls = 0;
    }
    else if (s_xpPhase == 2 && s_xpFrames == 90 && s_xpStartupCalls == 0)
    {
        // движок сам не начал загрузку — запускаем, как -[ES2Renderer renderTheScene] при первом старте
        idelta_log(@"xp: engine did not restart by itself (state %d) — calling iPad_Startup manually", g_EngineState);
        g_FirstRun = true;
        iPad_Startup();
        g_EngineState = 9;
        idelta_log(@"xp: manual iPad_Startup done, Run_Running=%d", Run_Running);
        s_xpPhase = 3;
        s_xpFrames = 0;
    }
    else if (s_xpPhase == 2 && s_xpStartupCalls > 0 && s_xpFrames > 5)
    {
        idelta_log(@"xp: engine restarted by itself (bundlePath calls %d)", s_xpStartupCalls);
        s_xpPhase = 3;
        s_xpFrames = 0;
    }
    else if (s_xpPhase == 3 && s_xpFrames >= 300)
    {
        idelta_log(@"xp: switch finished, Run_Running=%d, state %d", Run_Running, g_EngineState);
        s_xpPhase = 0;
    }
}

static void idelta_drawView(id self, SEL _cmd, id sender)
{
    if (s_launcherVisible && CACurrentMediaTime() > s_launcherMuteUntil)
        return;
    idelta_xpFrame(YES);
    ((void (*)(id, SEL, id))s_origDrawView)(self, _cmd, sender);
    idelta_xpFrame(NO);
}

static void idelta_holdEngineFrames(void)
{
    Class cls = NSClassFromString(@"EAGLView");
    Method m = cls != nil ? class_getInstanceMethod(cls, @selector(drawView:)) : NULL;
    if (m != NULL && s_origDrawView == NULL)
    {
        s_origDrawView = method_setImplementation(m, (IMP)idelta_drawView);
        idelta_log(@"engine frames held while the launcher is open");
    }
}static WKWebView *s_launcherView = nil;

// Номера строк tc_layout.txt и значения по умолчанию (порядок — как в tcl_save)
enum { TCL_LINES = 30 };
static NSString *const s_layoutDefaults[TCL_LINES] = {
    @"0", @"-1", @"-1", @"-1", @"-1", @"-1", @"-1", @"-1", @"-1",   // 0 скрыто, 1–8 положения
    @"1", @"1", @"1", @"1",                                          // 9–12 размеры
    @"0", @"1", @"1", @"0", @"0", @"0", @"0",                        // 13 стрелки, 14 геймпад, 15 видимость, 16 авто-перезапуск, 17 вибрация, 18 FPS, 19 скриншот
    @"1", @"1",                                                      // 20–21 чувствительность стика / тачпада
    @"0", @"0", @"0", @"1",                                          // 22 пауза, 23 Esc, 24 Enter, 25 F1
    @"0", @"0", @"1", @"2"                                           // 26 стиль, 27–29 назначение кнопок
};

static NSDictionary *idelta_launcherKeys(void)
{
    return @{ @"dpad": @13, @"gamepad": @14, @"relaunch": @16, @"haptics": @17, @"fps": @18, @"pause": @22, @"style": @26 };
}

static NSMutableArray *idelta_layoutLines(void)
{
    NSString *path = [idelta_documents() stringByAppendingPathComponent:@"tc_layout.txt"];
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *l in [s componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]])
        if ([l stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].length > 0)
            [lines addObject:l];
    while (lines.count < TCL_LINES)
        [lines addObject:s_layoutDefaults[lines.count]];
    return lines;
}

static NSString *idelta_langChoice(void)
{
    NSString *s = [NSString stringWithContentsOfFile:[idelta_documents() stringByAppendingPathComponent:@"idelta_lang.txt"] encoding:NSUTF8StringEncoding error:nil];
    s = [[s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    return ([s isEqualToString:@"ru"] || [s isEqualToString:@"en"]) ? s : @"auto";
}

static BOOL s_engineStarted = NO;   // движок уже запущен («Играть» нажимали) — путь игры менять поздно

static void idelta_closeLauncher(void)
{
    s_engineStarted = YES;
    if (!s_launcherVisible)
        return;
    s_launcherVisible = NO;
    WKWebView *v = s_launcherView;
    // плавно уходит: исчезает и чуть «подлетает» к зрителю
    [UIView animateWithDuration:0.35 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        v.alpha = 0;
        v.transform = CGAffineTransformMakeScale(1.04, 1.04);
    } completion:^(BOOL done) {
        if (!s_launcherVisible)
        {
            [v removeFromSuperview];
            v.transform = CGAffineTransformIdentity;
        }
    }];
    // на случай, если кадры были остановлены (пауза при сворачивании)
    if (s_engineView != nil && [s_engineView respondsToSelector:@selector(isAnimating)]
        && !((BOOL (*)(id, SEL))objc_msgSend)(s_engineView, @selector(isAnimating)))
        [s_engineView performSelector:@selector(startAnimation)];
    // звук игры возвращаем, когда лаунчер почти ушёл
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!s_launcherVisible)
            _IO_myKeyDown[IDELTA_KEY_BACKGROUND] = 0;
    });
    idelta_log(@"launcher: play");
}
// Сохранения для лаунчера из dr.ini: разделы [G_глава_слот] с Name, Time (кадры, 30 в секунду) и
// Date (дни от 30.12.1899, как date_current_datetime в GameMaker). Слоты 3+ — служебные (завершение главы)
static NSArray *idelta_launcherSaves(void)
{
    NSString *ini = [NSString stringWithContentsOfFile:[idelta_documents() stringByAppendingPathComponent:@"dr.ini"] encoding:NSUTF8StringEncoding error:nil];
    NSMutableArray *saves = [NSMutableArray array];
    NSMutableDictionary *cur = nil;
    for (NSString *raw in [ini componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]])
    {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        int ch = 0, slot = 0;
        if ([line hasPrefix:@"["])
        {
            cur = nil;
            if (sscanf(line.UTF8String, "[G_%d_%d]", &ch, &slot) == 2 && slot < 3)
            {
                cur = [NSMutableDictionary dictionaryWithDictionary:@{ @"ch": @(ch), @"slot": @(slot), @"name": @"", @"time": @0, @"date": @0 }];
                [saves addObject:cur];
            }
            continue;
        }
        NSRange eq = [line rangeOfString:@"="];
        if (cur == nil || eq.location == NSNotFound)
            continue;
        NSString *key = [line substringToIndex:eq.location];
        NSString *val = [[line substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\""]];
        if ([key isEqualToString:@"Name"])
            cur[@"name"] = val;
        else if ([key isEqualToString:@"Time"])
            cur[@"time"] = @([val doubleValue] / 30.0);
        else if ([key isEqualToString:@"Date"])
            cur[@"date"] = @(([val doubleValue] - 25569.0) * 86400000.0);
    }
    // пустые слоты (имя [EMPTY] или нет времени) не показываем
    return [saves filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *s, NSDictionary *b) {
        return [s[@"time"] doubleValue] > 0 && ![s[@"name"] isEqualToString:@"[EMPTY]"];
    }]];
}

// Настройки, язык устройства, версия и сохранения -> страница лаунчера
static void idelta_sendLauncherInit(WKWebView *web)
{
    NSMutableArray *lines = idelta_layoutLines();
    NSMutableDictionary *settings = [NSMutableDictionary dictionary];
    NSDictionary *keys = idelta_launcherKeys();
    for (NSString *k in keys)
        settings[k] = @((int)lroundf([lines[[keys[k] intValue]] floatValue]));
    settings[@"lang"] = idelta_langChoice();
    NSString *pref = [NSLocale preferredLanguages].firstObject.lowercaseString ?: @"";
    BOOL deviceRu = [pref hasPrefix:@"ru"] || [pref hasPrefix:@"uk"] || [pref hasPrefix:@"be"];
    NSString *version = [NSString stringWithContentsOfFile:[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"idelta_version.txt"] encoding:NSUTF8StringEncoding error:nil];
    version = [version stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSString *uilang = [[NSString stringWithContentsOfFile:[idelta_documents() stringByAppendingPathComponent:@"idelta_uilang.txt"] encoding:NSUTF8StringEncoding error:nil] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    settings[@"uilang"] = uilang.length > 0 ? uilang : @"auto";
    NSDictionary *init = @{ @"settings": settings, @"deviceRu": @(deviceRu), @"deviceLang": pref.length >= 2 ? [pref substringToIndex:2] : @"en",
                            @"version": version, @"saves": idelta_launcherSaves(), @"installed": @(s_gameInstalled),
                            @"steam": idelta_savedSteam()[@"name"] ?: @"",
                            @"steamToken": idelta_savedSteam()[@"token"] ?: @"",   // для приватных сохранений на сервере
                            @"kind": idelta_buildKind(),
                            @"gameVersion": idelta_installedGameVersion(),
                            @"translation": idelta_translationName(), @"canTranslate": @(idelta_gameDownloaded()),
                            @"translations": idelta_gameDownloaded() ? idelta_translationList() : @[],
                            @"icon": [UIApplication sharedApplication].alternateIconName ?: @"",
                            @"iconsSupported": @([UIApplication sharedApplication].supportsAlternateIcons),
                            @"installing": @(idelta_installing()),
                            @"ownFiles": @(idelta_ownFilesInstall()),
                            @"variants": idelta_variantList(),
                            @"install": idelta_installId(),
                            @"autobackup": @(idelta_autoBackupOn()),
                            @"backupTime": @([[NSUserDefaults standardUserDefaults] doubleForKey:@"idelta_backup_time"]),
                            @"device": idelta_deviceModel() };
    NSData *json = [NSJSONSerialization dataWithJSONObject:init options:0 error:nil];
    NSString *js = [NSString stringWithFormat:@"window.iDeltaInit(%@);", [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease]];
    [web evaluateJavaScript:js completionHandler:nil];
}

// ---- Установка игры с сервера iDelta (вход через Steam -> загрузка готовой игры -> распаковка) ----
// Сервер: cloud/src/index.js. Части игры — .tar.gz (patch/make_release.py) со ссылками внутри; ход установки
// отправляется в лаунчер: iDeltaProgress(этап, процент), iDeltaSteamResult({...}), iDeltaInstallError(текст)

static NSString *const IDELTA_SERVER = @"https://idelta.idelta.workers.dev";

static void idelta_js(NSString *js)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [s_launcherView evaluateJavaScript:js completionHandler:nil];
    });
}

static NSString *idelta_jsString(NSString *s)
{
    NSData *d = [NSJSONSerialization dataWithJSONObject:@[ s ?: @"" ] options:0 error:nil];
    NSString *arr = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease];
    return [arr substringWithRange:NSMakeRange(1, arr.length - 2)];  // ["..."] -> "..."
}

static void idelta_progress(int stage, double pct)
{
    idelta_js([NSString stringWithFormat:@"window.iDeltaProgress(%d, %.1f);", stage, pct]);
}

static void idelta_installError(NSString *msg)
{
    idelta_log(@"install error: %@", msg);
    idelta_js([NSString stringWithFormat:@"window.iDeltaInstallError(%@);", idelta_jsString(msg)]);
}

// Распаковка .tar.gz (обычные файлы, папки, ссылки; длинные имена GNU) в папку dest
static BOOL idelta_untar(NSString *archive, NSString *dest, NSString **error)
{
    gzFile gz = gzopen(archive.fileSystemRepresentation, "rb");
    if (gz == NULL) { *error = @"не открылся архив"; return NO; }
    NSFileManager *fm = [NSFileManager defaultManager];
    unsigned char header[512];
    NSString *longName = nil;
    char buf[65536];
    BOOL ok = YES;
    while (gzread(gz, header, 512) == 512)
    {
        BOOL empty = YES;
        for (int i = 0; i < 512 && empty; i++) if (header[i]) empty = NO;
        if (empty) break;
        unsigned long long size = strtoull([[[NSString alloc] initWithBytes:header + 124 length:12 encoding:NSASCIIStringEncoding] autorelease].UTF8String, NULL, 8);
        char type = (char)header[156];
        NSString *name = longName;
        longName = nil;
        if (name == nil)
        {
            NSString *prefix = [[[NSString alloc] initWithBytes:header + 345 length:strnlen((char *)header + 345, 155) encoding:NSUTF8StringEncoding] autorelease];
            NSString *n = [[[NSString alloc] initWithBytes:header length:strnlen((char *)header, 100) encoding:NSUTF8StringEncoding] autorelease];
            name = prefix.length > 0 && memcmp(header + 257, "ustar", 5) == 0 && header[262] == 0 ? [prefix stringByAppendingPathComponent:n] : n;
        }
        unsigned long long padded = (size + 511) / 512 * 512;
        if (type == 'L')
        {
            // GNU: следующее имя длиннее 100 символов — лежит в данных этой записи
            NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)padded];
            if (gzread(gz, d.mutableBytes, (unsigned)padded) != (int)padded) { ok = NO; break; }
            longName = [[[NSString alloc] initWithBytes:d.bytes length:strnlen((const char *)d.bytes, (size_t)size) encoding:NSUTF8StringEncoding] autorelease];
            continue;
        }
        if ([name containsString:@".."] || [name hasPrefix:@"/"]) { *error = @"подозрительный путь в архиве"; ok = NO; break; }
        NSString *path = [dest stringByAppendingPathComponent:name];
        [fm createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
        if (type == '5')
            [fm createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
        else if (type == '2')
        {
            NSString *target = [[[NSString alloc] initWithBytes:header + 157 length:strnlen((char *)header + 157, 100) encoding:NSUTF8StringEncoding] autorelease];
            [fm removeItemAtPath:path error:nil];
            symlink(target.fileSystemRepresentation, path.fileSystemRepresentation);
        }
        if (type == '0' || type == 0)
        {
            FILE *out = fopen(path.fileSystemRepresentation, "wb");
            if (out == NULL) { *error = @"не удалось записать файл (мало места?)"; ok = NO; break; }
            unsigned long long left = size;
            while (left > 0)
            {
                int want = (int)MIN((unsigned long long)sizeof(buf), left);
                int got = gzread(gz, buf, want);
                if (got <= 0 || fwrite(buf, 1, got, out) != (size_t)got) { ok = NO; break; }
                left -= got;
            }
            fclose(out);
            if (!ok) { *error = @"ошибка распаковки (мало места?)"; break; }
            if (padded > size && gzread(gz, buf, (unsigned)(padded - size)) != (int)(padded - size)) { ok = NO; break; }
        }
        else if (type != 'L' && padded > 0)
        {
            for (unsigned long long left = padded; left > 0;)
            {
                int got = gzread(gz, buf, (int)MIN((unsigned long long)sizeof(buf), left));
                if (got <= 0) { ok = NO; break; }
                left -= got;
            }
        }
    }
    gzclose(gz);
    if (!ok && *error == nil) *error = @"архив повреждён";
    return ok;
}

static NSString *idelta_sha256(NSString *path)
{
    FILE *f = fopen(path.fileSystemRepresentation, "rb");
    if (f == NULL) return @"";
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    char buf[1 << 16];
    size_t n;
    while ((n = fread(buf, 1, sizeof(buf), f)) > 0) CC_SHA256_Update(&ctx, buf, (CC_LONG)n);
    fclose(f);
    unsigned char md[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(md, &ctx);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", md[i]];
    return hex;
}

// Игра скачана — дальше движок берёт её из Documents/iDelta_game
static void idelta_useDownloadedGame(void)
{
    [s_overridePath release];
    s_overridePath = [idelta_gameRoot() copy];
    s_gameInstalled = YES;
    if (s_origBundlePath == NULL)
    {
        Method m = class_getInstanceMethod([NSBundle class], @selector(bundlePath));
        s_origBundlePath = method_setImplementation(m, (IMP)idelta_bundlePath);
    }
    idelta_log(@"downloaded game in use: %@", s_overridePath);
}

// ---- Установщик игры: фоновая загрузка iOS ----
// Все части ставятся в фоновую сессию сразу — iOS качает их, даже когда iDelta свёрнута или выгружена из памяти
// (кроме закрытия свайпом). Скачанная часть переносится в iDelta_game/_dl и распаковывается по одной; в фоне —
// в отведённое системой время, остаток — при открытии приложения. Состояние — _dl/state.json, поэтому после
// перезапуска приложения установка продолжается. В конце — уведомление (если iDelta не на экране)
static NSString *const kIDeltaDownloadSession = @"com.idelta.download";

static NSString *idelta_dlDir(void)
{
    return [idelta_gameRoot() stringByAppendingPathComponent:@"_dl"];
}

static void idelta_notify(NSString *title, NSString *body)
{
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateActive)
        return;   // приложение на экране — всё видно в лаунчере
    UNMutableNotificationContent *c = [[[UNMutableNotificationContent alloc] init] autorelease];
    c.title = title;
    c.body = body;
    c.sound = [UNNotificationSound defaultSound];
    UNNotificationRequest *r = [UNNotificationRequest requestWithIdentifier:[NSUUID UUID].UUIDString content:c trigger:nil];
    [[UNUserNotificationCenter currentNotificationCenter] addNotificationRequest:r withCompletionHandler:nil];
    idelta_log(@"notification: %@", title);
}

static void idelta_askNotifications(void)
{
    [[UNUserNotificationCenter currentNotificationCenter] requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
        completionHandler:^(BOOL granted, NSError *error) { idelta_log(@"notifications allowed: %d", granted); }];
}

@interface IDeltaInstaller : NSObject <NSURLSessionDownloadDelegate>
@property (nonatomic, retain) NSArray *files;          // [{name, size, sha256, url}] — что качать
@property (nonatomic, retain) NSDictionary *manifest;  // полный список с сервера (с версией) — сохраняется после установки
@property (nonatomic, retain) NSMutableSet *downloaded, *extracted;
@property (nonatomic, retain) NSMutableDictionary *written;   // имя части -> сколько байт уже скачано
@property (nonatomic, assign) long long totalBytes;
@property (nonatomic, assign) BOOL extracting, failed;
@property (nonatomic, retain) NSURLSession *session;
@property (nonatomic, copy) void (^backgroundDone)(void);     // от iOS: вызвать, когда события фоновой сессии разобраны
- (void)attach;
@end

@implementation IDeltaInstaller

- (NSString *)statePath { return [idelta_dlDir() stringByAppendingPathComponent:@"state.json"]; }

- (void)saveState
{
    NSDictionary *s = @{ @"manifest": self.manifest ?: @{}, @"files": self.files ?: @[],
                         @"downloaded": self.downloaded.allObjects ?: @[], @"extracted": self.extracted.allObjects ?: @[] };
    [[NSJSONSerialization dataWithJSONObject:s options:0 error:nil] writeToFile:[self statePath] atomically:YES];
}

- (BOOL)loadState
{
    NSData *d = [NSData dataWithContentsOfFile:[self statePath]];
    NSDictionary *s = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if (![s isKindOfClass:[NSDictionary class]] || [s[@"files"] count] == 0)
        return NO;
    self.manifest = s[@"manifest"];
    self.files = s[@"files"];
    self.downloaded = [NSMutableSet setWithArray:s[@"downloaded"] ?: @[]];
    self.extracted = [NSMutableSet setWithArray:s[@"extracted"] ?: @[]];
    self.written = [NSMutableDictionary dictionary];
    long long total = 0;
    for (NSDictionary *f in self.files) total += [f[@"size"] longLongValue];
    self.totalBytes = total;
    return YES;
}

// Фоновая сессия с постоянным id: после перезапуска приложения iOS отдаёт ей события уже идущих загрузок
- (void)attach
{
    if (self.session != nil)
        return;
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration backgroundSessionConfigurationWithIdentifier:kIDeltaDownloadSession];
    cfg.sessionSendsLaunchEvents = YES;
    cfg.discretionary = NO;
    cfg.timeoutIntervalForResource = 60 * 60 * 24;
    self.session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:[NSOperationQueue mainQueue]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(becameActive) name:UIApplicationDidBecomeActiveNotification object:nil];
}

- (void)becameActive { [self processReady]; }

- (NSDictionary *)fileNamed:(NSString *)name
{
    for (NSDictionary *f in self.files) if ([f[@"name"] isEqualToString:name]) return f;
    return nil;
}

- (void)startWithToken:(NSString *)token
{
    NSString *u = [NSString stringWithFormat:@"%@/files?token=%@", IDELTA_SERVER, token];
    idelta_progress(1, 15);
    idelta_askNotifications();
    [[[NSURLSession sharedSession] dataTaskWithURL:[NSURL URLWithString:u] completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSDictionary *m = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSArray *all = [m isKindOfClass:[NSDictionary class]] ? m[@"files"] : nil;
        if (all.count == 0) { idelta_installError(err ? idelta_netError(err) : @"сервер не отдал список файлов"); return; }
        // Обновление игры: части, которые уже стоят такими же (тот же sha256), не качаем заново
        NSDictionary *have = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[idelta_gameRoot() stringByAppendingPathComponent:@"manifest.json"]] ?: [NSData data] options:0 error:nil];
        NSMutableSet *haveSha = [NSMutableSet set];
        if ([have isKindOfClass:[NSDictionary class]])
            for (NSDictionary *f in have[@"files"]) if (f[@"sha256"]) [haveSha addObject:f[@"sha256"]];
        NSMutableArray *files = [NSMutableArray array];
        for (NSDictionary *f in all) if (![haveSha containsObject:f[@"sha256"]]) [files addObject:f];
        // Части с кодом глав (game.ios = код + вся графика, 100+ МБ): если для нашей версии есть разница с новой
        // (deltas, 1–2 МБ) и наш файл главы совпадает с её исходником — качаем разницу и собираем главу на месте
        NSString *haveVer = [have isKindOfClass:[NSDictionary class]] && [have[@"version"] isKindOfClass:[NSString class]] ? have[@"version"] : @"";
        BOOL noDelta = [[NSUserDefaults standardUserDefaults] boolForKey:@"idelta_nodelta"];
        NSMutableArray *plan = [NSMutableArray array];
        long long full = 0, small = 0;
        for (NSDictionary *f in files)
        {
            NSDictionary *d = [f[@"delta"] isKindOfClass:[NSDictionary class]] ? f[@"delta"][haveVer] : nil;
            NSString *target = [f[@"entries"] isKindOfClass:[NSDictionary class]] ? [[f[@"entries"] allKeys] firstObject] : nil;
            NSString *local = target ? [idelta_gameRoot() stringByAppendingPathComponent:target] : nil;
            full += [f[@"size"] longLongValue];
            if (!noDelta && [d isKindOfClass:[NSDictionary class]] && local && [idelta_sha256(local) isEqualToString:d[@"from"]])
            {
                // свой ключ isDelta: у целых частей с сервера ключ «delta» — словарь разниц, а не флаг
                [plan addObject:@{ @"name": f[@"name"], @"isDelta": @YES, @"size": d[@"size"], @"to": d[@"to"], @"target": target,
                                   @"url": [NSString stringWithFormat:@"%@/file/%@?token=%@", IDELTA_SERVER, d[@"path"], token] }];
                small += [d[@"size"] longLongValue];
            }
            else
            {
                [plan addObject:f];
                small += [f[@"size"] longLongValue];
            }
        }
        files = plan;
        idelta_log(@"install: %lu of %lu parts to download (background session), %lld MB instead of %lld MB thanks to deltas from %@",
                   (unsigned long)files.count, (unsigned long)all.count, small / 1048576, full / 1048576, haveVer.length ? haveVer : @"-");
        dispatch_async(dispatch_get_main_queue(), ^{
            NSFileManager *fm = [NSFileManager defaultManager];
            [fm removeItemAtPath:idelta_dlDir() error:nil];
            [fm createDirectoryAtPath:idelta_dlDir() withIntermediateDirectories:YES attributes:nil error:nil];
            [fm removeItemAtPath:[idelta_gameRoot() stringByAppendingPathComponent:@"idelta_installed.txt"] error:nil];
            self.manifest = m;
            self.files = files;
            self.downloaded = [NSMutableSet set];
            self.extracted = [NSMutableSet set];
            self.written = [NSMutableDictionary dictionary];
            self.failed = NO;
            long long total = 0;
            for (NSDictionary *f in files) total += [f[@"size"] longLongValue];
            self.totalBytes = total;
            [self saveState];
            [self attach];
            // прошлые незаконченные загрузки — отменить, затем поставить все части сразу
            [self.session getTasksWithCompletionHandler:^(NSArray *d, NSArray *up, NSArray *dl) {
                for (NSURLSessionTask *old in dl) [old cancel];
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (NSDictionary *f in self.files)
                    {
                        NSURLSessionDownloadTask *task = [self.session downloadTaskWithURL:[NSURL URLWithString:f[@"url"]]];
                        task.taskDescription = f[@"name"];
                        [task resume];
                    }
                    if (self.files.count == 0) [self processReady];
                });
            }];
        });
    }] resume];
}

- (long long)doneBytes
{
    long long n = 0;
    for (NSDictionary *f in self.files)
        n += [self.downloaded containsObject:f[@"name"]] ? [f[@"size"] longLongValue] : [self.written[f[@"name"]] longLongValue];
    return n;
}

- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)w totalBytesWritten:(int64_t)total totalBytesExpectedToWrite:(int64_t)expected
{
    // загрузка — 15…80 % полоски, распаковка — остальное
    if (t.taskDescription) self.written[t.taskDescription] = @(total);
    static CFTimeInterval lastSent = 0, sampleTime = 0;
    static long long sampleBytes = 0;
    static double mbps = 0;
    long long now = [self doneBytes];
    CFTimeInterval tnow = CACurrentMediaTime();
    if (sampleTime == 0 || now < sampleBytes) { sampleTime = tnow; sampleBytes = now; }
    if (tnow - sampleTime >= 0.5)
    {
        // скорость в мегабитах в секунду, сглаженная, чтобы цифры не прыгали
        double inst = (now - sampleBytes) * 8.0 / 1e6 / (tnow - sampleTime);
        mbps = mbps <= 0 ? inst : mbps * 0.7 + inst * 0.3;
        sampleTime = tnow;
        sampleBytes = now;
    }
    if (tnow - lastSent < 0.3)
        return;
    lastSent = tnow;
    double frac = self.totalBytes > 0 ? (double)now / self.totalBytes : 0;
    idelta_progress(2, 15 + 65 * frac);
    idelta_js([NSString stringWithFormat:@"window.iDeltaDownload(%.1f, %.0f, %.0f, %.1f);",
               frac * 100, now / 1048576.0, self.totalBytes / 1048576.0, mbps]);
}

- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)location
{
    NSString *name = t.taskDescription;
    NSInteger code = [t.response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)t.response).statusCode : 0;
    if (name == nil || code != 200)
        return;   // ошибку разберёт didCompleteWithError
    if (self.files == nil) [self loadState];
    // файл из location iOS удалит сразу после возврата — переносим немедленно
    NSString *dst = [idelta_dlDir() stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] createDirectoryAtPath:idelta_dlDir() withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:dst error:nil];
    [[NSFileManager defaultManager] moveItemAtURL:location toURL:[NSURL fileURLWithPath:dst] error:nil];
    [self.downloaded addObject:name];
    [self saveState];
    idelta_log(@"downloaded %@ (%lu/%lu)", name, (unsigned long)self.downloaded.count, (unsigned long)self.files.count);
    [self processReady];
}

// Распаковка скачанных частей по одной. В фоне — под фоновой задачей; не успели — продолжим при открытии
- (void)processReady
{
    if (self.extracting || self.failed || self.files == nil)
        return;
    NSDictionary *next = nil;
    for (NSDictionary *f in self.files)
        if ([self.downloaded containsObject:f[@"name"]] && ![self.extracted containsObject:f[@"name"]]) { next = f; break; }
    if (next == nil)
    {
        if (self.extracted.count == self.files.count) [self finish];
        else if (self.downloaded.count == self.files.count) idelta_log(@"all downloaded, waiting to extract");
        return;
    }
    self.extracting = YES;
    UIApplication *app = [UIApplication sharedApplication];
    __block UIBackgroundTaskIdentifier bg = [app beginBackgroundTaskWithName:@"idelta-extract" expirationHandler:^{
        // время вышло: распаковка этой части продолжится и закончится сама, но новые не начинаем
        idelta_log(@"background time is over during extraction");
        if (self.downloaded.count == self.files.count)
            idelta_notify(@"iDelta", @"Игра скачана. Откройте iDelta — установка закончится за минуту.");
        [app endBackgroundTask:bg];
        bg = UIBackgroundTaskInvalid;
    }];
    NSString *path = [idelta_dlDir() stringByAppendingPathComponent:next[@"name"]];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err = nil;
        BOOL ok;
        if ([next[@"isDelta"] isKindOfClass:[NSNumber class]] && [next[@"isDelta"] boolValue])
        {
            // разница: старый game.ios + патч -> новый, сверка по sha256, затем подмена файла
            NSString *target = [idelta_gameRoot() stringByAppendingPathComponent:next[@"target"]];
            NSString *fresh = [target stringByAppendingString:@".new"];
            ok = idelta_vcdiff(target, path, fresh, &err);
            if (ok && ![idelta_sha256(fresh) isEqualToString:next[@"to"]]) { ok = NO; err = @"не совпал"; }
            if (ok)
            {
                [[NSFileManager defaultManager] removeItemAtPath:target error:nil];
                ok = [[NSFileManager defaultManager] moveItemAtPath:fresh toPath:target error:nil];
            }
            if (!ok)
            {
                [[NSFileManager defaultManager] removeItemAtPath:fresh error:nil];
                [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"idelta_nodelta"];   // в следующий раз — целиком
                idelta_log(@"delta %@ failed: %@", next[@"name"], err);
                err = @"обновление главы не собралось — нажмите «Обновить» ещё раз, глава скачается целиком";
            }
        }
        else
        {
            ok = [idelta_sha256(path) isEqualToString:next[@"sha256"]];
            if (!ok) err = [NSString stringWithFormat:@"файл %@ скачался с ошибкой — попробуйте снова", next[@"name"]];
            if (ok) ok = idelta_untar(path, idelta_gameRoot(), &err);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.extracting = NO;
            if (!ok)
            {
                self.failed = YES;
                [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
                [self.downloaded removeObject:next[@"name"]];
                [self saveState];
                idelta_installError(err);
                idelta_notify(@"iDelta", @"Установка игры не удалась — откройте iDelta и попробуйте снова.");
            }
            else
            {
                [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
                [self.extracted addObject:next[@"name"]];
                [self saveState];
                idelta_progress(self.extracted.count < self.files.count ? 2 : 3, 80 + 20 * (double)self.extracted.count / MAX((NSUInteger)1, self.files.count));
                // в фоне не начинаем новую часть, если времени почти нет
                BOOL inBackground = app.applicationState != UIApplicationStateActive;
                if (!inBackground || app.backgroundTimeRemaining > 20)
                    [self processReady];
                else if (self.downloaded.count == self.files.count && self.extracted.count < self.files.count)
                    idelta_notify(@"iDelta", @"Игра скачана. Откройте iDelta — установка закончится за минуту.");
            }
            if (bg != UIBackgroundTaskInvalid) { [app endBackgroundTask:bg]; bg = UIBackgroundTaskInvalid; }
        });
    });
}

- (void)finish
{
    [@"1" writeToFile:[idelta_gameRoot() stringByAppendingPathComponent:@"idelta_installed.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [[NSJSONSerialization dataWithJSONObject:self.manifest options:0 error:nil] writeToFile:[idelta_gameRoot() stringByAppendingPathComponent:@"manifest.json"] atomically:YES];
    [[NSFileManager defaultManager] removeItemAtPath:idelta_dlDir() error:nil];
    idelta_useDownloadedGame();
    idelta_progress(4, 100);
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"idelta_nodelta"];
    idelta_log(@"install complete");
    NSString *version = [self.manifest isKindOfClass:[NSDictionary class]] && [self.manifest[@"version"] isKindOfClass:[NSString class]] ? self.manifest[@"version"] : @"";
    idelta_notify(@"iDelta", [NSString stringWithFormat:@"Игра %@ установлена — можно играть ✅", version]);
    self.files = nil;
}

- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)error
{
    NSInteger code = [t.response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)t.response).statusCode : 0;
    if (error != nil && error.code == NSURLErrorCancelled)
        return;
    if (error != nil || code == 403 || (code != 0 && code != 200))
    {
        idelta_log(@"download %@ failed: %@ (HTTP %ld)", t.taskDescription, error, (long)code);
        [self.session getTasksWithCompletionHandler:^(NSArray *d, NSArray *up, NSArray *dl) {
            for (NSURLSessionTask *other in dl) [other cancel];
        }];
        self.failed = YES;
        if (code == 403)
            idelta_installError(@"доступ к загрузке закрыт или вход устарел — войдите через Steam снова");
        else
            idelta_installError(error ? idelta_netError(error) : [NSString stringWithFormat:@"сервер ответил %ld", (long)code]);
        idelta_notify(@"iDelta", @"Загрузка игры прервалась — откройте iDelta и нажмите «Повторить».");
    }
}

- (void)URLSessionDidFinishEventsForBackgroundURLSession:(NSURLSession *)session
{
    if (self.backgroundDone)
    {
        void (^done)(void) = [[self.backgroundDone retain] autorelease];
        self.backgroundDone = nil;
        done();
    }
}

@end
static IDeltaInstaller *s_installer = nil;

static BOOL idelta_installing(void)
{
    return s_installer != nil && s_installer.files != nil;
}
static id s_authSession = nil;   // ASWebAuthenticationSession, держим до конца входа

@interface IDeltaAuthAnchor : NSObject <ASWebAuthenticationPresentationContextProviding>
@end

@implementation IDeltaAuthAnchor
- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session API_AVAILABLE(ios(13.0))
{
    return [UIApplication sharedApplication].keyWindow;
}
@end

// Сохранённый вход Steam (Library — не виден в «Файлах»): {token, name}. Сервер держит вход полгода и продлевает его
static NSString *idelta_steamFile(void)
{
    NSString *lib = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject;
    return [lib stringByAppendingPathComponent:@"idelta_steam.json"];
}

static NSDictionary *idelta_savedSteam(void)
{
    NSData *d = [NSData dataWithContentsOfFile:idelta_steamFile()];
    NSDictionary *s = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return [s isKindOfClass:[NSDictionary class]] && [s[@"token"] isKindOfClass:[NSString class]] ? s : nil;
}

static void idelta_saveSteam(NSString *token, NSString *name)
{
    NSData *d = [NSJSONSerialization dataWithJSONObject:@{ @"token": token, @"name": name ?: @"" } options:0 error:nil];
    [d writeToFile:idelta_steamFile() atomically:YES];
}

static void idelta_steamResult(NSString *status, NSString *name)
{
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{ @"status": status, @"name": name ?: @"" } options:0 error:nil];
    idelta_js([NSString stringWithFormat:@"window.iDeltaSteamResult(%@);", [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease]]);
}

static void idelta_startInstall(NSString *token)
{
    if (s_installer == nil) s_installer = [[IDeltaInstaller alloc] init];
    [s_installer startWithToken:token];
}

// Вход через официальную страницу Steam в системном окне iOS (пароль видит только Steam)
static void idelta_steamWebLogin(void)
{
    NSURL *url = [NSURL URLWithString:[IDELTA_SERVER stringByAppendingString:@"/login"]];
    ASWebAuthenticationSession *session = [[ASWebAuthenticationSession alloc] initWithURL:url callbackURLScheme:@"idelta"
        completionHandler:^(NSURL *callback, NSError *error) {
            [s_authSession release];
            s_authSession = nil;
            if (callback == nil)
            {
                idelta_log(@"steam login cancelled: %@", error);
                return;  // окно закрыли — лаунчер остаётся на экране входа
            }
            NSURLComponents *c = [NSURLComponents componentsWithURL:callback resolvingAgainstBaseURL:NO];
            NSMutableDictionary *q = [NSMutableDictionary dictionary];
            for (NSURLQueryItem *it in c.queryItems) if (it.value) q[it.name] = it.value;
            NSString *status = q[@"status"] ?: @"failed";
            idelta_log(@"steam login: %@", status);
            idelta_steamResult(status, q[@"name"]);
            if ([status isEqualToString:@"ok"] && q[@"token"])
            {
                idelta_saveSteam(q[@"token"], q[@"name"]);   // в следующий раз — без страницы Steam
                idelta_startInstall(q[@"token"]);
            }
        }];
    if (@available(iOS 13.0, *))
    {
        static IDeltaAuthAnchor *anchor = nil;
        if (anchor == nil) anchor = [[IDeltaAuthAnchor alloc] init];
        session.presentationContextProvider = anchor;
        session.prefersEphemeralWebBrowserSession = NO;
    }
    s_authSession = session;
    if (![session start])
        idelta_installError(@"не удалось открыть вход Steam");
}

// «Войти через Steam»: если вход сохранён и ещё действует — сразу к загрузке, иначе страница Steam
static void idelta_steamLogin(void)
{
    NSDictionary *saved = idelta_savedSteam();
    if (saved == nil)
    {
        idelta_steamWebLogin();
        return;
    }
    NSString *token = saved[@"token"];
    NSString *u = [NSString stringWithFormat:@"%@/me?token=%@", IDELTA_SERVER, token];
    [[[NSURLSession sharedSession] dataTaskWithURL:[NSURL URLWithString:u] completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
        NSDictionary *me = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (code == 200 && [me isKindOfClass:[NSDictionary class]] && [me[@"ok"] boolValue])
            {
                idelta_log(@"saved steam login ok: %@", me[@"name"]);
                idelta_saveSteam(token, me[@"name"]);
                idelta_steamResult(@"ok", me[@"name"]);
                idelta_startInstall(token);
            }
            else if (code == 403)
            {
                // вход истёк или доступ отозван — забываем и входим заново
                [[NSFileManager defaultManager] removeItemAtPath:idelta_steamFile() error:nil];
                idelta_steamWebLogin();
            }
            else
                idelta_installError(err ? [NSString stringWithFormat:@"нет соединения: %@", err.localizedDescription] : @"сервер не ответил");
        });
    }] resume];
}
// ---- Свой перевод (русификатор) из архива .zip ----
// Архив — вся папка игры с установленным русификатором или только его папка lang. Находим в нём папку
// перевода (lang/ с settings.json — формат DeltranslatePatch, движок которого уже есть в игре) и распаковываем
// только её в Documents/iDelta_game/games/lang. Имена в архивах Windows без UTF-8 — в кодировке CP866

static NSString *idelta_translationDir(void)
{
    return [idelta_gameRoot() stringByAppendingPathComponent:@"games/lang"];
}

// Название установленного перевода (settings.json -> name); пусто, если перевода нет
static NSString *idelta_translationName(void)
{
    NSString *dir = s_gameInstalled && !idelta_gameDownloaded()
        ? [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"games/lang"]   // личная сборка: встроенный
        : idelta_translationDir();
    NSData *d = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"settings.json"]];
    NSDictionary *s = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    id n = [s isKindOfClass:[NSDictionary class]] ? s[@"name"] : nil;
    return [n isKindOfClass:[NSString class]] ? n : (d ? @"?" : @"");
}

// ---- Несколько переводов ----
// Все установленные переводы лежат в iDelta_game/translations/<id>/, активный — в games/lang (оттуда его берёт игра).
// В папке перевода файл .idelta_id хранит её id. Переключение — переименование папок, мгновенно
static NSString *idelta_translationsStore(void)
{
    return [idelta_gameRoot() stringByAppendingPathComponent:@"translations"];
}

static NSDictionary *idelta_translationInfo(NSString *dir)
{
    NSData *d = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"settings.json"]];
    NSDictionary *s = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if (![s isKindOfClass:[NSDictionary class]])
        s = @{};
    NSString *(^str)(NSString *) = ^NSString *(NSString *k) { return [s[k] isKindOfClass:[NSString class]] ? s[k] : @""; };
    return @{ @"name": str(@"name").length ? str(@"name") : @"?", @"lang": str(@"lang_code"), @"desc": str(@"description") };
}

static NSString *idelta_activeTranslationId(void)
{
    NSString *active = idelta_translationDir();
    if (![[NSFileManager defaultManager] fileExistsAtPath:[active stringByAppendingPathComponent:@"settings.json"]])
        return @"";
    NSString *id_ = [[NSString stringWithContentsOfFile:[active stringByAppendingPathComponent:@".idelta_id"] encoding:NSUTF8StringEncoding error:nil]
                     stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (id_.length == 0)
    {
        // установлен до этой версии — даём id
        id_ = @"t1";
        [id_ writeToFile:[active stringByAppendingPathComponent:@".idelta_id"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    return id_;
}

// Список для лаунчера: [{id, name, lang, desc, active}]
static NSArray *idelta_translationList(void)
{
    NSMutableArray *list = [NSMutableArray array];
    NSString *activeId = idelta_activeTranslationId();
    if (activeId.length)
    {
        NSMutableDictionary *i = [[idelta_translationInfo(idelta_translationDir()) mutableCopy] autorelease];
        i[@"id"] = activeId; i[@"active"] = @YES;
        [list addObject:i];
    }
    for (NSString *id_ in [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:idelta_translationsStore() error:nil] sortedArrayUsingSelector:@selector(compare:)])
    {
        NSString *dir = [idelta_translationsStore() stringByAppendingPathComponent:id_];
        if ([id_ hasPrefix:@"."] || ![[NSFileManager defaultManager] fileExistsAtPath:[dir stringByAppendingPathComponent:@"settings.json"]])
            continue;
        NSMutableDictionary *i = [[idelta_translationInfo(dir) mutableCopy] autorelease];
        i[@"id"] = id_; i[@"active"] = @NO;
        [list addObject:i];
    }
    return list;
}

// Сделать активным перевод id ("" — оригинал без перевода): текущий уходит в хранилище
static BOOL idelta_activateTranslation(NSString *id_)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:idelta_translationsStore() withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *current = idelta_activeTranslationId();
    if ([current isEqualToString:id_])
        return YES;
    if (current.length)
    {
        NSString *back = [idelta_translationsStore() stringByAppendingPathComponent:current];
        [fm removeItemAtPath:back error:nil];
        [fm moveItemAtPath:idelta_translationDir() toPath:back error:nil];
    }
    else
        [fm removeItemAtPath:idelta_translationDir() error:nil];   // пустая/битая папка
    BOOL ok = YES;
    if (id_.length)
        ok = [fm moveItemAtPath:[idelta_translationsStore() stringByAppendingPathComponent:id_] toPath:idelta_translationDir() error:nil];
    idelta_log(@"translation: %@ -> %@ (%d)", current.length ? current : @"original", id_.length ? id_ : @"original", ok);
    return ok;
}

// Новый перевод из временной папки: в хранилище под новым id и сразу включить
static NSString *idelta_storeTranslation(NSString *tmp)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:idelta_translationsStore() withIntermediateDirectories:YES attributes:nil error:nil];
    int n = 1;
    NSString *id_;
    do { id_ = [NSString stringWithFormat:@"t%d", n++]; }
    while ([fm fileExistsAtPath:[idelta_translationsStore() stringByAppendingPathComponent:id_]] || [idelta_activeTranslationId() isEqualToString:id_]);
    [id_ writeToFile:[tmp stringByAppendingPathComponent:@".idelta_id"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [fm moveItemAtPath:tmp toPath:[idelta_translationsStore() stringByAppendingPathComponent:id_] error:nil];
    idelta_activateTranslation(id_);
    return idelta_translationName();
}

static void idelta_deleteTranslation(NSString *id_)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    if (id_.length && [idelta_activeTranslationId() isEqualToString:id_])
        [fm removeItemAtPath:idelta_translationDir() error:nil];
    else if (id_.length && ![id_ containsString:@"/"] && ![id_ containsString:@".."])
        [fm removeItemAtPath:[idelta_translationsStore() stringByAppendingPathComponent:id_] error:nil];
    idelta_log(@"translation deleted: %@", id_);
}
static uint32_t idelta_le32(const unsigned char *p) { return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24); }
static uint16_t idelta_le16(const unsigned char *p) { return (uint16_t)(p[0] | (p[1] << 8)); }

static BOOL idelta_extractTranslation(NSString *zipPath, NSString **outName, NSString **error)
{
    FILE *f = fopen(zipPath.fileSystemRepresentation, "rb");
    if (f == NULL) { *error = @"не открылся архив"; return NO; }
    fseeko(f, 0, SEEK_END);
    off_t size = ftello(f);
    // конец центрального каталога — в последних 64 КБ
    off_t tail = MIN(size, (off_t)(65536 + 22));
    NSMutableData *end = [NSMutableData dataWithLength:(NSUInteger)tail];
    fseeko(f, size - tail, SEEK_SET);
    fread(end.mutableBytes, 1, (size_t)tail, f);
    const unsigned char *e = (const unsigned char *)end.bytes;
    long eocd = -1;
    for (long i = (long)tail - 22; i >= 0; i--)
        if (idelta_le32(e + i) == 0x06054b50) { eocd = i; break; }
    if (eocd < 0) { fclose(f); *error = @"это не .zip архив"; return NO; }
    uint64_t cdSize = idelta_le32(e + eocd + 12), cdOffset = idelta_le32(e + eocd + 16);
    uint64_t count = idelta_le16(e + eocd + 10);
    // ZIP64 (архивы больше 4 ГБ или >65535 файлов): настоящие значения — в записи ZIP64 перед концом каталога
    if (eocd >= 20 && idelta_le32(e + eocd - 20) == 0x07064b50)
    {
        unsigned char z[56];
        uint64_t z64 = idelta_le32(e + eocd - 20 + 8) | ((uint64_t)idelta_le32(e + eocd - 20 + 12) << 32);
        fseeko(f, (off_t)z64, SEEK_SET);
        if (fread(z, 1, 56, f) == 56 && idelta_le32(z) == 0x06064b50)
        {
            count = idelta_le32(z + 32) | ((uint64_t)idelta_le32(z + 36) << 32);
            cdSize = idelta_le32(z + 40) | ((uint64_t)idelta_le32(z + 44) << 32);
            cdOffset = idelta_le32(z + 48) | ((uint64_t)idelta_le32(z + 52) << 32);
        }
    }
    NSMutableData *cd = [NSMutableData dataWithLength:(NSUInteger)cdSize];
    fseeko(f, (off_t)cdOffset, SEEK_SET);
    if (fread(cd.mutableBytes, 1, (size_t)cdSize, f) != cdSize) { fclose(f); *error = @"архив повреждён"; return NO; }

    // записи каталога: имя, метод, размеры, смещение
    NSMutableArray *entries = [NSMutableArray array];
    NSString *prefix = nil;
    const unsigned char *p = (const unsigned char *)cd.bytes, *pend = p + cdSize;
    NSStringEncoding dos = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingDOSRussian);
    for (uint64_t i = 0; i < count && p + 46 <= pend && idelta_le32(p) == 0x02014b50; i++)
    {
        uint16_t flags = idelta_le16(p + 8), method = idelta_le16(p + 10);
        uint64_t csize = idelta_le32(p + 20), usize = idelta_le32(p + 24);
        uint16_t nlen = idelta_le16(p + 28), xlen = idelta_le16(p + 30), clen = idelta_le16(p + 32);
        uint64_t local = idelta_le32(p + 42);
        // ZIP64: значения 0xFFFFFFFF лежат в доп. поле 0x0001 (по порядку: размер, сжатый размер, смещение)
        for (const unsigned char *x = p + 46 + nlen, *xend = x + xlen; x + 4 <= xend && x + 4 <= pend; )
        {
            uint16_t id = idelta_le16(x), sz = idelta_le16(x + 2);
            const unsigned char *v = x + 4;
            if (id == 0x0001)
            {
                if (usize == 0xFFFFFFFF && v + 8 <= x + 4 + sz) { usize = idelta_le32(v) | ((uint64_t)idelta_le32(v + 4) << 32); v += 8; }
                if (csize == 0xFFFFFFFF && v + 8 <= x + 4 + sz) { csize = idelta_le32(v) | ((uint64_t)idelta_le32(v + 4) << 32); v += 8; }
                if (local == 0xFFFFFFFF && v + 8 <= x + 4 + sz) { local = idelta_le32(v) | ((uint64_t)idelta_le32(v + 4) << 32); }
            }
            x += 4 + sz;
        }
        NSString *name = nil;
        if (flags & 0x800) name = [[[NSString alloc] initWithBytes:p + 46 length:nlen encoding:NSUTF8StringEncoding] autorelease];
        if (name == nil) name = [[[NSString alloc] initWithBytes:p + 46 length:nlen encoding:NSUTF8StringEncoding] autorelease];
        if (name == nil) name = [[[NSString alloc] initWithBytes:p + 46 length:nlen encoding:dos] autorelease];
        name = [name stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
        if (name != nil)
        {
            [entries addObject:@{ @"name": name, @"method": @(method), @"csize": @(csize), @"usize": @(usize), @"local": @(local) }];
            // папка перевода: .../lang/settings.json (берём самую короткую — корень перевода)
            if ([name.lowercaseString hasSuffix:@"lang/settings.json"] || [name.lowercaseString isEqualToString:@"settings.json"])
            {
                NSString *pre = [name substringToIndex:name.length - @"settings.json".length];
                if (prefix == nil || pre.length < prefix.length) prefix = pre;
            }
        }
        p += 46 + nlen + xlen + clen;
    }
    if (prefix == nil) { fclose(f); *error = @"в архиве не нашлось папки перевода (lang с settings.json)"; return NO; }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmp = [idelta_gameRoot() stringByAppendingPathComponent:@"games/lang_new"];
    [fm removeItemAtPath:tmp error:nil];
    BOOL ok = YES;
    NSMutableSet *written = [NSMutableSet set];
    NSMutableArray *upper = [NSMutableArray array];
    NSString *why = nil;   // причина сбоя — в сообщение
    unsigned char *inbuf = (unsigned char *)malloc(1 << 16), *outbuf = (unsigned char *)malloc(1 << 16);
    for (NSDictionary *en in entries)
    {
        NSString *name = en[@"name"];
        if (![name hasPrefix:prefix] || [name hasSuffix:@"/"]) continue;
        NSString *rel = [name substringFromIndex:prefix.length];
        if (rel.length == 0 || [rel containsString:@".."]) continue;
        NSString *path = [tmp stringByAppendingPathComponent:rel];
        [fm createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
        unsigned char lh[30];
        int method = [en[@"method"] intValue];
        if (method != 0 && method != 8)
        {
            // 9 = Deflate64 (так иногда жмёт «Сжать» в Проводнике Windows), 12/14/93/95 — bzip2/lzma/zstd/xz из 7-Zip
            why = [NSString stringWithFormat:@"архив сжат методом %d, который iPhone не умеет распаковывать. Пересожмите обычным ZIP (Deflate) — например, через 7-Zip или «Сжать» в приложении «Файлы»", method];
            ok = NO; break;
        }
        fseeko(f, (off_t)[en[@"local"] unsignedLongLongValue], SEEK_SET);
        if (fread(lh, 1, 30, f) != 30 || idelta_le32(lh) != 0x04034b50) { why = [NSString stringWithFormat:@"архив повреждён (%@)", rel]; ok = NO; break; }
        fseeko(f, idelta_le16(lh + 26) + idelta_le16(lh + 28), SEEK_CUR);
        FILE *out = fopen(path.fileSystemRepresentation, "wb");
        if (out == NULL) { why = [NSString stringWithFormat:@"не удалось создать файл %@", rel]; ok = NO; break; }
        uint64_t left = [en[@"csize"] unsignedLongLongValue];
        BOOL ended = NO;
        z_stream zs;
        memset(&zs, 0, sizeof(zs));
        if (method == 8) inflateInit2(&zs, -MAX_WBITS);
        while (left > 0 && ok && !ended)
        {
            size_t want = (size_t)MIN((uint64_t)(1 << 16), left);
            size_t got = fread(inbuf, 1, want, f);
            if (got == 0) { why = [NSString stringWithFormat:@"архив обрывается (%@) — скачайте его заново", rel]; ok = NO; break; }
            left -= got;
            if (method == 0) { fwrite(inbuf, 1, got, out); continue; }
            zs.next_in = inbuf;
            zs.avail_in = (uInt)got;
            do {
                zs.next_out = outbuf;
                zs.avail_out = 1 << 16;
                int r = inflate(&zs, Z_NO_FLUSH);
                // Z_BUF_ERROR — просто «нечего делать дальше» (вход кончился ровно на заполненном выходе), это не ошибка
                if (r != Z_OK && r != Z_STREAM_END && r != Z_BUF_ERROR) { why = [NSString stringWithFormat:@"архив повреждён (%@, zlib %d)", rel, r]; ok = NO; break; }
                fwrite(outbuf, 1, (1 << 16) - zs.avail_out, out);
                if (r == Z_STREAM_END) { ended = YES; break; }
                if (r == Z_BUF_ERROR) break;
            } while (zs.avail_out == 0);
        }
        if (method == 8) inflateEnd(&zs);
        fclose(out);
        if (!ok) break;
        [written addObject:rel];
        NSString *file = rel.lastPathComponent;
        if (![file isEqualToString:file.lowercaseString]) [upper addObject:rel];
    }
    free(inbuf);
    free(outbuf);
    fclose(f);
    if (!ok) { [fm removeItemAtPath:tmp error:nil]; *error = why ?: @"не удалось распаковать перевод"; idelta_log(@"translation zip failed: %@", *error); return NO; }
    // GameMaker на iOS ищет файлы по имени в нижнем регистре — ссылки для имён с большими буквами
    for (NSString *rel in upper)
    {
        NSString *lower = [[rel stringByDeletingLastPathComponent] stringByAppendingPathComponent:rel.lastPathComponent.lowercaseString];
        if (![written containsObject:lower])
            symlink(rel.lastPathComponent.fileSystemRepresentation, [tmp stringByAppendingPathComponent:lower].fileSystemRepresentation);
    }
    *outName = idelta_storeTranslation(tmp);
    idelta_log(@"translation installed: %@ (%lu files)", *outName, (unsigned long)written.count);
    return YES;
}

// Из папки: сама папка перевода (с settings.json), папка игры с lang/ внутри или поглубже (до 3 уровней)
static BOOL idelta_copyTranslationFolder(NSString *folder, NSString **outName, NSString **error)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = nil;
    if ([fm fileExistsAtPath:[folder stringByAppendingPathComponent:@"settings.json"]])
        root = folder;
    else
    {
        NSDirectoryEnumerator *en = [fm enumeratorAtPath:folder];
        for (NSString *rel in en)
        {
            if (en.level > 4) { [en skipDescendants]; continue; }
            if ([rel.lastPathComponent isEqualToString:@"settings.json"]
                && [[[rel stringByDeletingLastPathComponent] lastPathComponent].lowercaseString isEqualToString:@"lang"])
            {
                NSString *cand = [folder stringByAppendingPathComponent:[rel stringByDeletingLastPathComponent]];
                if (root == nil || cand.length < root.length) root = cand;
            }
        }
    }
    if (root == nil) { *error = @"в папке не нашлось перевода (lang с settings.json)"; return NO; }
    NSString *tmp = [idelta_gameRoot() stringByAppendingPathComponent:@"games/lang_new"];
    [fm removeItemAtPath:tmp error:nil];
    [fm createDirectoryAtPath:[tmp stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *e = nil;
    if (![fm copyItemAtPath:root toPath:tmp error:&e]) { *error = [NSString stringWithFormat:@"не удалось скопировать перевод: %@", e.localizedDescription]; return NO; }
    // ссылки с именами в нижнем регистре (GameMaker на iOS ищет файлы так)
    int files = 0;
    for (NSString *rel in [[fm enumeratorAtPath:tmp] allObjects])
    {
        BOOL dir = NO;
        [fm fileExistsAtPath:[tmp stringByAppendingPathComponent:rel] isDirectory:&dir];
        if (dir) continue;
        files++;
        NSString *file = rel.lastPathComponent;
        if ([file isEqualToString:file.lowercaseString]) continue;
        NSString *lower = [tmp stringByAppendingPathComponent:[[rel stringByDeletingLastPathComponent] stringByAppendingPathComponent:file.lowercaseString]];
        if (![fm fileExistsAtPath:lower])
            symlink(file.fileSystemRepresentation, lower.fileSystemRepresentation);
    }
    *outName = idelta_storeTranslation(tmp);
    idelta_log(@"translation installed from folder: %@ (%d files)", *outName, files);
    return YES;
}
static void idelta_translationResult(NSString *name, NSString *error)
{
    NSDictionary *r = error ? @{ @"error": error, @"list": idelta_translationList() } : @{ @"name": name ?: @"", @"list": idelta_translationList() };
    NSData *json = [NSJSONSerialization dataWithJSONObject:r options:0 error:nil];
    idelta_js([NSString stringWithFormat:@"window.iDeltaTranslation && window.iDeltaTranslation(%@);", [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease]]);
}

@interface IDeltaZipPicker : NSObject <UIDocumentPickerDelegate>
@end

@implementation IDeltaZipPicker
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *url = urls.firstObject;
    if (url == nil) return;
    idelta_js(@"window.iDeltaTranslation && window.iDeltaTranslation({busy: true});");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSString *name = nil, *err = nil;
        BOOL isDir = NO;
        [[NSFileManager defaultManager] fileExistsAtPath:url.path isDirectory:&isDir];
        BOOL ok = isDir ? idelta_copyTranslationFolder(url.path, &name, &err) : idelta_extractTranslation(url.path, &name, &err);
        if (scoped) [url stopAccessingSecurityScopedResource];
        dispatch_async(dispatch_get_main_queue(), ^{ idelta_translationResult(ok ? name : nil, ok ? nil : err); });
    });
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker {}
@end

static void idelta_pickTranslation(BOOL folder)
{
    static IDeltaZipPicker *delegate = nil;
    if (delegate == nil) delegate = [[IDeltaZipPicker alloc] init];
    UIDocumentPickerViewController *picker = [[[UIDocumentPickerViewController alloc] initWithDocumentTypes:(folder ? @[ @"public.folder" ] : @[ @"public.zip-archive", @"com.pkware.zip-archive" ]) inMode:UIDocumentPickerModeOpen] autorelease];  // читаем на месте, без копии на 1,6 ГБ
    picker.delegate = delegate;
    UIViewController *root = [UIApplication sharedApplication].keyWindow.rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    [root presentViewController:picker animated:YES completion:nil];
}

// Понятный текст сетевой ошибки: самые частые причины — без интернета или приложению запрещены данные
static NSString *idelta_netError(NSError *err)
{
    if (err == nil)
        return @"";
    switch (err.code)
    {
        case NSURLErrorDataNotAllowed:
            return @"iOS запретила iDelta интернет: Настройки → Сотовая связь → включите iDelta (или Настройки → iDelta → Беспроводные данные → WLAN и сотовые)";
        case NSURLErrorNotConnectedToInternet:
            return @"нет интернета — подключитесь к Wi-Fi или мобильной сети";
        case NSURLErrorTimedOut:
            return @"сервер не ответил вовремя — попробуйте ещё раз";
        case NSURLErrorNetworkConnectionLost:
            return @"связь оборвалась — попробуйте ещё раз";
        default:
            return err.localizedDescription;
    }
}
// ---- Сохранения игроков на сервере: поделиться своими / импортировать чужие ----
// Файлы сохранений — как у экспорта (idelta_isSaveFile): filechN_M, dr.ini, config_N.ini в Documents.
// Перед импортом текущие сохранения копируются в Documents/iDelta_saves_backup/<дата-время>/

static void idelta_savesResult(NSDictionary *r)
{
    NSData *json = [NSJSONSerialization dataWithJSONObject:r options:0 error:nil];
    idelta_js([NSString stringWithFormat:@"window.iDeltaSaves && window.iDeltaSaves(%@);", [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease]]);
}

static void idelta_savesUpload(NSString *title, BOOL isPrivate)
{
    NSString *docs = idelta_documents();
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:docs error:nil])
    {
        // на сервер — только сохранения игры (не настройки и не служебные файлы порта)
        if (!([name hasPrefix:@"filech"] || [name isEqualToString:@"dr.ini"] || ([name hasPrefix:@"config_"] && [name hasSuffix:@".ini"])))
            continue;
        NSData *d = [NSData dataWithContentsOfFile:[docs stringByAppendingPathComponent:name]];
        if (d) files[name] = [d base64EncodedStringWithOptions:0];
    }
    BOOL hasChapter = NO;
    for (NSString *name in files) if ([name hasPrefix:@"filech"]) hasChapter = YES;
    if (!hasChapter) { idelta_savesResult(@{ @"error": @"в этой iDelta ещё нет сохранений глав — сначала поиграйте или импортируйте" }); return; }
    NSData *body = [NSJSONSerialization dataWithJSONObject:@{ @"title": title ?: @"", @"files": files, @"private": @(isPrivate) } options:0 error:nil];
    NSString *token = idelta_savedSteam()[@"token"];
    NSString *u = [IDELTA_SERVER stringByAppendingString:@"/saves/upload"];
    if (token) u = [u stringByAppendingFormat:@"?token=%@", token];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:u]];
    req.HTTPMethod = @"POST";
    req.HTTPBody = body;
    [req setValue:@"application/json" forHTTPHeaderField:@"content-type"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (code == 200) idelta_savesResult(@{ @"uploaded": @YES });
            else if (code == 507) idelta_savesResult(@{ @"error": @"full" });
            else
            {
                // текст ошибки от сервера, если он есть
                NSDictionary *j = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                NSString *srv = [j isKindOfClass:[NSDictionary class]] && [j[@"error"] isKindOfClass:[NSString class]] ? j[@"error"] : nil;
                idelta_log(@"saves upload failed: %ld %@ %@", (long)code, srv ?: @"", err ?: @"");
                idelta_savesResult(@{ @"error": err ? idelta_netError(err) : [NSString stringWithFormat:@"сервер ответил %ld%@", (long)code, srv ? [@": " stringByAppendingString:srv] : @""] });
            }
        });
    }] resume];
}

static void idelta_savesImport(NSString *saveId)
{
    NSString *u = [NSString stringWithFormat:@"%@/saves/get?id=%@", IDELTA_SERVER, saveId];
    NSString *token = idelta_savedSteam()[@"token"];
    if (token) u = [u stringByAppendingFormat:@"&token=%@", token];   // приватные отдаются только владельцу
    [[[NSURLSession sharedSession] dataTaskWithURL:[NSURL URLWithString:u] completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSDictionary *files = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![files isKindOfClass:[NSDictionary class]] || files.count == 0 || files[@"error"])
            {
                idelta_savesResult(@{ @"error": err ? idelta_netError(err) : @"не удалось скачать сохранение" });
                return;
            }
            NSFileManager *fm = [NSFileManager defaultManager];
            NSString *docs = idelta_documents();
            // резервная копия текущих сохранений
            NSDateFormatter *df = [[[NSDateFormatter alloc] init] autorelease];
            df.dateFormat = @"yyyy-MM-dd_HH-mm-ss";
            NSString *backup = [[docs stringByAppendingPathComponent:@"iDelta_saves_backup"] stringByAppendingPathComponent:[df stringFromDate:[NSDate date]]];
            [fm createDirectoryAtPath:backup withIntermediateDirectories:YES attributes:nil error:nil];
            for (NSString *name in [fm contentsOfDirectoryAtPath:docs error:nil])
                if ([name hasPrefix:@"filech"] || [name isEqualToString:@"dr.ini"] || ([name hasPrefix:@"config_"] && [name hasSuffix:@".ini"]))
                    [fm copyItemAtPath:[docs stringByAppendingPathComponent:name] toPath:[backup stringByAppendingPathComponent:name] error:nil];
            int n = 0;
            for (NSString *name in files)
            {
                if ([name containsString:@"/"] || [name containsString:@".."]) continue;
                NSData *d = [[[NSData alloc] initWithBase64EncodedString:files[name] options:0] autorelease];
                if (d && [d writeToFile:[docs stringByAppendingPathComponent:name] atomically:YES]) n++;
            }
            idelta_log(@"saves imported: %@ (%d files), backup %@", saveId, n, backup.lastPathComponent);
            idelta_savesResult(@{ @"imported": @(n), @"backup": backup.lastPathComponent });
        });
    }] resume];
}

// ---- «Скачать .ipa»: новая сборка скачивается в приложение, потом окно «Поделиться» (Файлы, TrollStore, AirDrop) ----
static NSString *idelta_updateKey(void)
{
    return [[NSString stringWithContentsOfFile:[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"idelta_update_key.txt"] encoding:NSUTF8StringEncoding error:nil] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static void idelta_ipaResult(NSDictionary *r)
{
    NSData *json = [NSJSONSerialization dataWithJSONObject:r options:0 error:nil];
    idelta_js([NSString stringWithFormat:@"window.iDeltaIpa && window.iDeltaIpa(%@);", [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease]]);
}

static void idelta_shareFile(NSString *path)
{
    UIActivityViewController *share = [[[UIActivityViewController alloc] initWithActivityItems:@[ [NSURL fileURLWithPath:path] ] applicationActivities:nil] autorelease];
    UIViewController *root = [UIApplication sharedApplication].keyWindow.rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    // на iPad окно «Поделиться» — всплывающее, ему нужна точка привязки
    share.popoverPresentationController.sourceView = root.view;
    share.popoverPresentationController.sourceRect = CGRectMake(root.view.bounds.size.width / 2, root.view.bounds.size.height / 2, 1, 1);
    share.popoverPresentationController.permittedArrowDirections = 0;
    [root presentViewController:share animated:YES completion:nil];
}

@interface IDeltaIpaDownload : NSObject <NSURLSessionDownloadDelegate>
@property (nonatomic, copy) NSString *fileName;
@property (nonatomic, assign) CFAbsoluteTime lastReport;
@end

@implementation IDeltaIpaDownload
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didWriteData:(int64_t)bytes totalBytesWritten:(int64_t)written totalBytesExpectedToWrite:(int64_t)total
{
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - self.lastReport < 0.25) return;
    self.lastReport = now;
    dispatch_async(dispatch_get_main_queue(), ^{
        idelta_ipaResult(@{ @"progress": @(total > 0 ? (double)written / total : 0), @"mb": @(written / 1048576), @"totalMb": @(total > 0 ? total / 1048576 : 0) });
    });
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didFinishDownloadingToURL:(NSURL *)location
{
    NSInteger code = [task.response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)task.response).statusCode : 0;
    if (code != 200)
    {
        dispatch_async(dispatch_get_main_queue(), ^{ idelta_ipaResult(@{ @"error": [NSString stringWithFormat:@"сервер ответил %ld", (long)code] }); });
        return;
    }
    // файл временный — переносим сразу (в tmp, чтобы не попадал в «Файлы» и бэкапы); прошлые .ipa — удалить
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"iDelta_update"];
    [fm removeItemAtPath:dir error:nil];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *name = task.response.suggestedFilename;
    if (![name.pathExtension.lowercaseString isEqualToString:@"ipa"]) name = self.fileName;
    NSString *path = [dir stringByAppendingPathComponent:name];
    NSError *err = nil;
    BOOL ok = [fm moveItemAtPath:location.path toPath:path error:&err];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!ok) { idelta_ipaResult(@{ @"error": err.localizedDescription ?: @"не удалось сохранить файл" }); return; }
        idelta_log(@"ipa downloaded: %@", name);
        idelta_ipaResult(@{ @"done": @YES, @"name": name });
        idelta_shareFile(path);
    });
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
    if (error && error.code != NSURLErrorCancelled)
        dispatch_async(dispatch_get_main_queue(), ^{ idelta_ipaResult(@{ @"error": idelta_netError(error) }); });
    [session finishTasksAndInvalidate];
}
@end

static void idelta_downloadIpa(NSString *version)
{
    NSString *key = idelta_updateKey();
    // личная сборка — по ключу (сервер отдаёт последнюю), публичная — открыто
    NSString *u = key.length > 0
        ? [NSString stringWithFormat:@"%@/update/latest?key=%@&kind=%@", IDELTA_SERVER, key, idelta_buildKind()]
        : [IDELTA_SERVER stringByAppendingString:@"/update/public/ipa"];
    IDeltaIpaDownload *d = [[[IDeltaIpaDownload alloc] init] autorelease];
    d.fileName = [NSString stringWithFormat:@"%@_%@.ipa", key.length > 0 ? @"iDelta_debug" : @"iDelta", version.length ? version : @"new"];
    // сессия держит делегат до finishTasksAndInvalidate
    NSURLSession *s = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration] delegate:d delegateQueue:nil];
    [[s downloadTaskWithURL:[NSURL URLWithString:u]] resume];
    idelta_log(@"ipa download started: %@", key.length > 0 ? @"private" : @"public");
    idelta_ipaResult(@{ @"progress": @0, @"mb": @0, @"totalMb": @0 });
}

// ---- «Проверить и починить игру» (скачанная игра) ----
// В manifest.json установленной игры у каждой части есть список файлов с размерами (entries) и ссылок (links).
// Сверяем с тем, что лежит в Documents/iDelta_game. Испорченные части помечаем в manifest.json (стираем sha256),
// и обычное «Обновить игру» скачивает заново только их
static NSArray *s_brokenParts = nil;

static void idelta_verifyResult(NSDictionary *r)
{
    NSData *json = [NSJSONSerialization dataWithJSONObject:r options:0 error:nil];
    idelta_js([NSString stringWithFormat:@"window.iDeltaVerify && window.iDeltaVerify(%@);", [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease]]);
}

static void idelta_verifyGame(void)
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *root = idelta_gameRoot();
        NSData *d = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"manifest.json"]];
        NSDictionary *m = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        NSArray *parts = [m isKindOfClass:[NSDictionary class]] ? m[@"files"] : nil;
        BOOL hasList = NO;
        for (NSDictionary *p in parts) if ([p[@"entries"] isKindOfClass:[NSDictionary class]]) hasList = YES;
        if (parts.count == 0 || !hasList)
        {
            dispatch_async(dispatch_get_main_queue(), ^{ idelta_verifyResult(@{ @"noList": @YES }); });
            return;
        }
        NSMutableArray *broken = [NSMutableArray array];
        long long badBytes = 0;
        int checked = 0, missing = 0, wrong = 0;
        struct stat st;
        for (NSDictionary *p in parts)
        {
            BOOL bad = NO;
            NSDictionary *entries = p[@"entries"];
            for (NSString *rel in entries)
            {
                checked++;
                NSString *path = [root stringByAppendingPathComponent:rel];
                if (stat(path.fileSystemRepresentation, &st) != 0) { missing++; bad = YES; }
                else if ((long long)st.st_size != [entries[rel] longLongValue]) { wrong++; bad = YES; }
            }
            for (NSString *rel in p[@"links"])
            {
                checked++;
                if (lstat([root stringByAppendingPathComponent:rel].fileSystemRepresentation, &st) != 0) { missing++; bad = YES; }
            }
            if (bad)
            {
                [broken addObject:p[@"name"]];
                badBytes += [p[@"size"] longLongValue];
            }
        }
        idelta_log(@"verify game: %d checked, %d missing, %d wrong size, broken parts: %@", checked, missing, wrong, broken);
        dispatch_async(dispatch_get_main_queue(), ^{
            [s_brokenParts release];
            s_brokenParts = [broken copy];
            idelta_verifyResult(@{ @"checked": @(checked), @"missing": @(missing), @"wrong": @(wrong),
                                   @"broken": broken, @"badMb": @((badBytes + 1048575) / 1048576) });
        });
    });
}

// Пометить испорченные части в manifest.json, чтобы установщик скачал их заново
static BOOL idelta_markBrokenParts(void)
{
    NSString *path = [idelta_gameRoot() stringByAppendingPathComponent:@"manifest.json"];
    NSData *d = [NSData dataWithContentsOfFile:path];
    NSMutableDictionary *m = d ? [[[NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] retain] autorelease] : nil;
    if (![m isKindOfClass:[NSDictionary class]] || s_brokenParts.count == 0)
        return NO;
    for (NSMutableDictionary *p in m[@"files"])
        if ([s_brokenParts containsObject:p[@"name"]])
            p[@"sha256"] = @"repair";
    [[NSJSONSerialization dataWithJSONObject:m options:0 error:nil] writeToFile:path atomically:YES];
    idelta_log(@"repair: marked %@", s_brokenParts);
    return YES;
}

// ---- Установка из своих файлов Steam ----
// Игрок выбирает в «Файлах» папку DELTARUNE со своего ПК. Мы проверяем data.win (или data.orig.win, если стоит
// русификатор) по sha256 из patches.json, качаем маленькие патчи xdelta (VCDIFF) и собираем из data.win наши
// game.ios, а остальные файлы игры (музыка, звуки, ролики) копируем. Вход через Steam не нужен.

// Декодер VCDIFF (RFC 3284), как его пишет xdelta3 с -A -S none: без вторичного сжатия и своей таблицы кодов;
// окна с исходником (VCD_SOURCE) или уже собранным результатом (VCD_TARGET), контрольная сумма окна Adler-32
enum { VC_NOOP = 0, VC_ADD = 1, VC_RUN = 2, VC_COPY = 3 };
typedef struct { unsigned char type1, size1, mode1, type2, size2, mode2; } IDeltaVcCode;

static void idelta_vcTable(IDeltaVcCode *t)
{
    int i = 0;
    t[i++] = (IDeltaVcCode){ VC_RUN, 0, 0, VC_NOOP, 0, 0 };
    for (int size = 0; size < 18; size++) t[i++] = (IDeltaVcCode){ VC_ADD, (unsigned char)size, 0, VC_NOOP, 0, 0 };
    for (int mode = 0; mode < 9; mode++)
    {
        t[i++] = (IDeltaVcCode){ VC_COPY, 0, (unsigned char)mode, VC_NOOP, 0, 0 };
        for (int size = 4; size < 19; size++) t[i++] = (IDeltaVcCode){ VC_COPY, (unsigned char)size, (unsigned char)mode, VC_NOOP, 0, 0 };
    }
    for (int mode = 0; mode < 6; mode++)
        for (int a = 1; a < 5; a++)
            for (int c = 4; c < 7; c++) t[i++] = (IDeltaVcCode){ VC_ADD, (unsigned char)a, 0, VC_COPY, (unsigned char)c, (unsigned char)mode };
    for (int mode = 6; mode < 9; mode++)
        for (int a = 1; a < 5; a++) t[i++] = (IDeltaVcCode){ VC_ADD, (unsigned char)a, 0, VC_COPY, 4, (unsigned char)mode };
    for (int mode = 0; mode < 9; mode++) t[i++] = (IDeltaVcCode){ VC_COPY, 4, (unsigned char)mode, VC_ADD, 1, 0 };
}

// Число переменной длины (по 7 бит, старшие вперёд); NO — вышли за конец
static BOOL idelta_vcInt(const unsigned char *b, size_t end, size_t *pos, uint64_t *out)
{
    uint64_t v = 0;
    for (int n = 0; n < 10; n++)
    {
        if (*pos >= end) return NO;
        unsigned char c = b[(*pos)++];
        v = (v << 7) | (c & 0x7F);
        if (!(c & 0x80)) { *out = v; return YES; }
    }
    return NO;
}

static void *idelta_mapFile(NSString *path, size_t *size)
{
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NULL;
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size == 0) { close(fd); return NULL; }
    void *p = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (p == MAP_FAILED) return NULL;
    *size = (size_t)st.st_size;
    return p;
}

static BOOL idelta_vcdiff(NSString *srcPath, NSString *patchPath, NSString *outPath, NSString **error)
{
    size_t srcLen = 0, plen = 0;
    const unsigned char *src = (const unsigned char *)idelta_mapFile(srcPath, &srcLen);
    const unsigned char *pb = (const unsigned char *)idelta_mapFile(patchPath, &plen);
    FILE *out = fopen(outPath.fileSystemRepresentation, "w+b");
    BOOL ok = NO;
    unsigned char *t = NULL, *seg = NULL;
    size_t p = 5;            // объявлены до первого goto (в C++ через инициализацию прыгать нельзя)
    uint64_t outLen = 0;
    IDeltaVcCode table[256];
    idelta_vcTable(table);
#define VC_FAIL(msg) do { *error = (msg); goto done; } while (0)
    if (src == NULL || pb == NULL || out == NULL) VC_FAIL(@"не удалось открыть файлы для патча");
    if (plen < 5 || pb[0] != 0xD6 || pb[1] != 0xC3 || pb[2] != 0xC4 || pb[3] != 0) VC_FAIL(@"патч повреждён");
    if (pb[4] & 0x03) VC_FAIL(@"патч в неподдерживаемом формате");
    if (pb[4] & 0x04) { uint64_t n; if (!idelta_vcInt(pb, plen, &p, &n)) VC_FAIL(@"патч повреждён"); p += (size_t)n; }
    while (p < plen)
    {
        unsigned char win = pb[p++];
        uint64_t segLen = 0, segPos = 0, deltaLen, tLen, dataLen, instLen, addrLen;
        const unsigned char *segp = NULL;
        if (win & 0x03)
        {
            if (!idelta_vcInt(pb, plen, &p, &segLen) || !idelta_vcInt(pb, plen, &p, &segPos)) VC_FAIL(@"патч повреждён");
            if (win & 0x01)
            {
                if (segPos + segLen > srcLen) VC_FAIL(@"патч не подходит к этому data.win");
                segp = src + segPos;
            }
            else
            {
                // окно ссылается на уже собранную часть результата
                if (segPos + segLen > outLen) VC_FAIL(@"патч повреждён");
                free(seg);
                seg = (unsigned char *)malloc((size_t)segLen + 1);
                fflush(out);
                fseeko(out, (off_t)segPos, SEEK_SET);
                if (fread(seg, 1, (size_t)segLen, out) != segLen) VC_FAIL(@"ошибка чтения результата");
                fseeko(out, 0, SEEK_END);
                segp = seg;
            }
        }
        if (!idelta_vcInt(pb, plen, &p, &deltaLen)) VC_FAIL(@"патч повреждён");
        size_t deltaEnd = p + (size_t)deltaLen;
        if (deltaEnd > plen || !idelta_vcInt(pb, plen, &p, &tLen) || p >= plen) VC_FAIL(@"патч повреждён");
        if (pb[p++] != 0) VC_FAIL(@"патч в неподдерживаемом формате");
        if (!idelta_vcInt(pb, plen, &p, &dataLen) || !idelta_vcInt(pb, plen, &p, &instLen) || !idelta_vcInt(pb, plen, &p, &addrLen)) VC_FAIL(@"патч повреждён");
        BOOL hasSum = (win & 0x04) != 0;
        uLong sum = 0;
        if (hasSum) { if (p + 4 > plen) VC_FAIL(@"патч повреждён"); sum = ((uLong)pb[p] << 24) | ((uLong)pb[p + 1] << 16) | ((uLong)pb[p + 2] << 8) | pb[p + 3]; p += 4; }
        size_t data = p, inst = p + (size_t)dataLen, addr = inst + (size_t)instLen;
        size_t instEnd = addr, addrEnd = addr + (size_t)addrLen, dataEnd = inst;
        if (addrEnd != deltaEnd) VC_FAIL(@"патч повреждён");
        free(t);
        t = (unsigned char *)malloc((size_t)tLen + 1);
        if (t == NULL) VC_FAIL(@"не хватает памяти");
        uint64_t tpos = 0, nearc[4] = { 0, 0, 0, 0 };
        int nearSlot = 0;
        static uint64_t same[3 * 256];
        memset(same, 0, sizeof(same));
        while (inst < instEnd)
        {
            IDeltaVcCode c = table[pb[inst++]];
            for (int k = 0; k < 2; k++)
            {
                unsigned char type = k ? c.type2 : c.type1, mode = k ? c.mode2 : c.mode1;
                uint64_t size = k ? c.size2 : c.size1;
                if (type == VC_NOOP) continue;
                if (size == 0 && !idelta_vcInt(pb, instEnd, &inst, &size)) VC_FAIL(@"патч повреждён");
                if (tpos + size > tLen) VC_FAIL(@"патч повреждён");
                if (type == VC_ADD)
                {
                    if (data + size > dataEnd) VC_FAIL(@"патч повреждён");
                    memcpy(t + tpos, pb + data, (size_t)size);
                    data += (size_t)size;
                }
                else if (type == VC_RUN)
                {
                    if (data >= dataEnd) VC_FAIL(@"патч повреждён");
                    memset(t + tpos, pb[data++], (size_t)size);
                }
                else
                {
                    uint64_t here = segLen + tpos, a, v;
                    if (mode == 0) { if (!idelta_vcInt(pb, addrEnd, &addr, &a)) VC_FAIL(@"патч повреждён"); }
                    else if (mode == 1) { if (!idelta_vcInt(pb, addrEnd, &addr, &v) || v > here) VC_FAIL(@"патч повреждён"); a = here - v; }
                    else if (mode < 6) { if (!idelta_vcInt(pb, addrEnd, &addr, &v)) VC_FAIL(@"патч повреждён"); a = nearc[mode - 2] + v; }
                    else { if (addr >= addrEnd) VC_FAIL(@"патч повреждён"); a = same[(mode - 6) * 256 + pb[addr++]]; }
                    nearc[nearSlot] = a;
                    nearSlot = (nearSlot + 1) % 4;
                    same[a % (3 * 256)] = a;
                    if (a >= here) VC_FAIL(@"патч повреждён");
                    // копия может перекрываться с тем, что пишется сейчас — по байту
                    for (uint64_t i = 0; i < size; i++)
                    {
                        uint64_t x = a + i;
                        t[tpos + i] = x < segLen ? segp[x] : t[x - segLen];
                    }
                }
                tpos += size;
            }
        }
        if (tpos != tLen) VC_FAIL(@"патч повреждён");
        if (hasSum && adler32(adler32(0L, Z_NULL, 0), t, (uInt)tLen) != sum) VC_FAIL(@"патч не подходит к этому data.win (контрольная сумма)");
        if (fwrite(t, 1, (size_t)tLen, out) != tLen) VC_FAIL(@"не хватает места на iPhone");
        outLen += tLen;
        p = deltaEnd;
    }
    ok = YES;
done:
#undef VC_FAIL
    free(t);
    free(seg);
    if (out) fclose(out);
    if (src) munmap((void *)src, srcLen);
    if (pb) munmap((void *)pb, plen);
    if (!ok) [[NSFileManager defaultManager] removeItemAtPath:outPath error:nil];
    return ok;
}

// Скачать файл синхронно (мы и так в фоновом потоке)
static NSData *idelta_fetch(NSString *url, NSString **error)
{
    __block NSData *result = nil;
    __block NSError *err = nil;
    __block NSInteger code = 0;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:60];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        result = [d retain];
        err = [e retain];
        code = [r isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)r).statusCode : 0;
        dispatch_semaphore_signal(sem);
    }] resume];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    dispatch_release(sem);
    [result autorelease];
    [err autorelease];
    if (err || code != 200) { *error = err ? idelta_netError(err) : [NSString stringWithFormat:@"сервер ответил %ld", (long)code]; return nil; }
    return result;
}

// Копия папки игры: всё, кроме data.win/data.orig.win (из них собирается game.ios), + ссылки строчными именами
static BOOL idelta_copyGameDir(NSString *from, NSString *to, BOOL topLevel, int *copied, NSString **error)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *name in [fm contentsOfDirectoryAtPath:from error:nil])
    {
        NSString *lower = name.lowercaseString;
        NSString *s = [from stringByAppendingPathComponent:name];
        BOOL dir = NO;
        [fm fileExistsAtPath:s isDirectory:&dir];
        if ([lower isEqualToString:@"data.win"] || [lower isEqualToString:@"data.orig.win"] || [name hasPrefix:@"."])
            continue;
        if (topLevel)
        {
            // в корне — только общие файлы игры: музыка и options.ini (главы копируются отдельно; exe, dll,
            // русификатор и прочее не нужны)
            if (!(dir && [lower isEqualToString:@"mus"]) && ![lower isEqualToString:@"options.ini"])
                continue;
        }
        NSString *d = [to stringByAppendingPathComponent:name];
        if (dir)
        {
            if (!idelta_copyGameDir(s, d, NO, copied, error)) return NO;
            continue;
        }
        [fm removeItemAtPath:d error:nil];
        NSError *e = nil;
        if (![fm copyItemAtPath:s toPath:d error:&e])
        {
            *error = [NSString stringWithFormat:@"не удалось скопировать %@: %@", name, e.localizedDescription];
            return NO;
        }
        (*copied)++;
        if (![name isEqualToString:lower] && ![fm fileExistsAtPath:[to stringByAppendingPathComponent:lower]])
            symlink(name.fileSystemRepresentation, [to stringByAppendingPathComponent:lower].fileSystemRepresentation);
    }
    return YES;
}

static NSString *idelta_sha256(NSString *path);

static void idelta_installFromFolder(NSString *picked)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    // папка DELTARUNE могла оказаться внутри выбранной
    NSString *root = picked;
    if (![fm fileExistsAtPath:[root stringByAppendingPathComponent:@"chapter1_windows"]])
        for (NSString *name in [fm contentsOfDirectoryAtPath:picked error:nil])
            if ([fm fileExistsAtPath:[[picked stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"chapter1_windows"]])
                { root = [picked stringByAppendingPathComponent:name]; break; }
    NSString *err = nil;
    NSString *gr = idelta_gameRoot();
    idelta_progress(0, 5);
    if (![fm fileExistsAtPath:[root stringByAppendingPathComponent:@"chapter1_windows"]])
    {
        idelta_installError(@"это не папка DELTARUNE: внутри нет chapter1_windows. Выберите папку игры из Steam (steamapps/common/DELTARUNE)");
        return;
    }
    NSData *idx = idelta_fetch([IDELTA_SERVER stringByAppendingString:@"/patches/patches.json"], &err);
    NSDictionary *index = idx ? [NSJSONSerialization JSONObjectWithData:idx options:0 error:nil] : nil;
    NSArray *items = [index isKindOfClass:[NSDictionary class]] ? index[@"items"] : nil;
    if (items.count == 0) { idelta_installError(err ?: @"сервер не отдал список патчей"); return; }

    // 1. какие data.win подходят (с русификатором оригинал лежит как data.orig.win)
    NSMutableDictionary *sources = [NSMutableDictionary dictionary];
    int n = 0;
    for (NSDictionary *it in items)
    {
        NSString *dir = [it[@"dir"] length] ? [root stringByAppendingPathComponent:it[@"dir"]] : root;
        NSString *found = nil;
        for (NSString *cand in @[ @"data.win", @"data.orig.win" ])
        {
            NSString *path = [dir stringByAppendingPathComponent:cand];
            if ([fm fileExistsAtPath:path] && [idelta_sha256(path) isEqualToString:it[@"source"]]) { found = path; break; }
        }
        if (found == nil)
        {
            idelta_log(@"own files: %@ — no matching data.win", it[@"name"]);
            idelta_installError([NSString stringWithFormat:@"%@: data.win не той версии. Нужна текущая версия DELTARUNE из Steam — в Steam: «Свойства» → «Установленные файлы» → «Проверить целостность», затем скопируйте папку заново.", it[@"name"]]);
            return;
        }
        sources[it[@"name"]] = found;
        idelta_progress(0, 5 + 25 * (double)(++n) / items.count);
    }

    // 2. копия файлов игры
    [fm createDirectoryAtPath:gr withIntermediateDirectories:YES attributes:nil error:nil];
    [fm removeItemAtPath:[gr stringByAppendingPathComponent:@"idelta_installed.txt"] error:nil];
    int copied = 0;
    if (!idelta_copyGameDir(root, [gr stringByAppendingPathComponent:@"games"], YES, &copied, &err)) { idelta_installError(err); return; }
    idelta_progress(1, 40);
    for (int ch = 1; ch <= 5; ch++)
    {
        NSString *cdir = [gr stringByAppendingPathComponent:[NSString stringWithFormat:@"c%d/games", ch]];
        if (!idelta_copyGameDir([root stringByAppendingPathComponent:[NSString stringWithFormat:@"chapter%d_windows", ch]], cdir, NO, &copied, &err)) { idelta_installError(err); return; }
        [fm removeItemAtPath:[cdir stringByAppendingPathComponent:@"shared"] error:nil];
        symlink("../../games", [cdir stringByAppendingPathComponent:@"shared"].fileSystemRepresentation);
        idelta_progress(1, 40 + 6 * ch);
    }
    // английский: lang_en/ (как make_lang_en.ps1 при сборке)
    NSString *en = [gr stringByAppendingPathComponent:@"games/lang_en"];
    [fm createDirectoryAtPath:en withIntermediateDirectories:YES attributes:nil error:nil];
    [@"{}" writeToFile:[en stringByAppendingPathComponent:@"strings.json"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    for (int ch = 1; ch <= 5; ch++)
    {
        NSString *d = [en stringByAppendingPathComponent:[NSString stringWithFormat:@"chapter%d", ch]];
        [fm createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *orig = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"chapter%d_windows/lang/lang_en.json", ch]];
        [fm removeItemAtPath:[d stringByAppendingPathComponent:@"strings.json"] error:nil];
        if (![fm copyItemAtPath:orig toPath:[d stringByAppendingPathComponent:@"strings.json"] error:nil])
            [@"{}" writeToFile:[d stringByAppendingPathComponent:@"strings.json"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [@"{}" writeToFile:[d stringByAppendingPathComponent:@"chapter_settings.json"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    idelta_log(@"own files: copied %d files", copied);

    // 3. патчи: data.win -> game.ios
    n = 0;
    for (NSDictionary *it in items)
    {
        NSData *patch = idelta_fetch([NSString stringWithFormat:@"%@/patches/%@", IDELTA_SERVER, it[@"patch"]], &err);
        if (patch == nil) { idelta_installError(err); return; }
        NSString *pp = [NSTemporaryDirectory() stringByAppendingPathComponent:it[@"patch"]];
        [patch writeToFile:pp atomically:NO];
        NSString *target = [gr stringByAppendingPathComponent:it[@"target"]];
        [fm createDirectoryAtPath:[target stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
        BOOL ok = idelta_vcdiff(sources[it[@"name"]], pp, target, &err);
        [fm removeItemAtPath:pp error:nil];
        if (ok && ![idelta_sha256(target) isEqualToString:it[@"result"]]) { ok = NO; err = @"собранный файл не совпал с ожидаемым"; }
        if (!ok) { idelta_installError([NSString stringWithFormat:@"%@: %@", it[@"name"], err]); return; }
        idelta_progress(1, 70 + 28 * (double)(++n) / items.count);
    }

    // 4. готово: своя «версия» — обновление игры у таких установок тоже идёт через выбор папки
    NSDictionary *manifest = @{ @"version": index[@"version"] ?: @"", @"source": @"own", @"files": @[] };
    [[NSJSONSerialization dataWithJSONObject:manifest options:0 error:nil] writeToFile:[gr stringByAppendingPathComponent:@"manifest.json"] atomically:YES];
    [@"1" writeToFile:[gr stringByAppendingPathComponent:@"idelta_installed.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    dispatch_async(dispatch_get_main_queue(), ^{
        idelta_useDownloadedGame();
        idelta_progress(2, 100);
        idelta_log(@"own files: install complete (%@)", index[@"version"]);
    });
}

@interface IDeltaGamePicker : NSObject <UIDocumentPickerDelegate>
@end

@implementation IDeltaGamePicker
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *url = urls.firstObject;
    if (url == nil) return;
    idelta_progress(0, 2);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        idelta_installFromFolder(url.path);
        if (scoped) [url stopAccessingSecurityScopedResource];
    });
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker {}
@end

static void idelta_pickGameFolder(void)
{
    static IDeltaGamePicker *delegate = nil;
    if (delegate == nil) delegate = [[IDeltaGamePicker alloc] init];
    UIDocumentPickerViewController *picker = [[[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[ @"public.folder" ] inMode:UIDocumentPickerModeOpen] autorelease];
    picker.delegate = delegate;
    UIViewController *root = [UIApplication sharedApplication].keyWindow.rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    [root presentViewController:picker animated:YES completion:nil];
}

// ---- Версии игры: своя копия игры с изменёнными файлами (другой русификатор, мод) рядом с оригиналом ----
// Documents/iDelta_variants/<id>/overlay — только отличающиеся файлы (по путям игры: games/…, cN/games/…),
// variant.json — описание. Изменённые data.win собирает в game.ios сервер (GitHub, тот же патч порта).
// Включённая версия: <id>/view — дерево ссылок на оригинал, поверх — файлы из overlay; bundlePath -> view.
// Оригинал не трогается, переключение — в Настройках, действует со следующего запуска игры
static NSString *s_xpRoot;   // корень оригинальной игры (бандл или iDelta_game) — задаётся при старте

static NSString *idelta_variantsDir(void)
{
    return [idelta_documents() stringByAppendingPathComponent:@"iDelta_variants"];
}

static NSString *idelta_activeVariant(void)
{
    NSString *s = [[NSString stringWithContentsOfFile:[idelta_documents() stringByAppendingPathComponent:@"idelta_variant.txt"] encoding:NSUTF8StringEncoding error:nil]
                   stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0 || [s containsString:@"/"]) return @"";
    return [[NSFileManager defaultManager] fileExistsAtPath:[[idelta_variantsDir() stringByAppendingPathComponent:s] stringByAppendingPathComponent:@"variant.json"]] ? s : @"";
}

static NSArray *idelta_variantList(void)
{
    NSMutableArray *list = [NSMutableArray array];
    NSString *active = idelta_activeVariant();
    for (NSString *id_ in [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:idelta_variantsDir() error:nil] sortedArrayUsingSelector:@selector(compare:)])
    {
        NSData *d = [NSData dataWithContentsOfFile:[[idelta_variantsDir() stringByAppendingPathComponent:id_] stringByAppendingPathComponent:@"variant.json"]];
        NSDictionary *v = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if (![v isKindOfClass:[NSDictionary class]]) continue;
        NSMutableDictionary *i = [[v mutableCopy] autorelease];
        i[@"id"] = id_;
        i[@"active"] = @([id_ isEqualToString:active]);
        [list addObject:i];
    }
    return list;
}

// Дерево-«вид» версии: папки games и c1…c5 оригинала ссылками, поверх — файлы версии
static void idelta_mirror(NSString *from, NSString *to)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *name in [fm contentsOfDirectoryAtPath:from error:nil])
    {
        NSString *s = [from stringByAppendingPathComponent:name], *d = [to stringByAppendingPathComponent:name];
        NSDictionary *a = [fm attributesOfItemAtPath:s error:nil];
        if ([a.fileType isEqualToString:NSFileTypeSymbolicLink])
        {
            NSString *target = [fm destinationOfSymbolicLinkAtPath:s error:nil];
            if (target) symlink(target.fileSystemRepresentation, d.fileSystemRepresentation);   // относительные ссылки (shared, строчные имена) работают и тут
        }
        else if ([a.fileType isEqualToString:NSFileTypeDirectory])
            idelta_mirror(s, d);
        else
            symlink(s.fileSystemRepresentation, d.fileSystemRepresentation);
    }
}

static NSString *idelta_buildVariantView(NSString *id_)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *vdir = [idelta_variantsDir() stringByAppendingPathComponent:id_];
    NSString *view = [vdir stringByAppendingPathComponent:@"view"], *overlay = [vdir stringByAppendingPathComponent:@"overlay"];
    [fm removeItemAtPath:view error:nil];
    for (NSString *top in @[ @"games", @"c1", @"c2", @"c3", @"c4", @"c5" ])
        if ([fm fileExistsAtPath:[s_xpRoot stringByAppendingPathComponent:top]])
            idelta_mirror([s_xpRoot stringByAppendingPathComponent:top], [view stringByAppendingPathComponent:top]);
    int n = 0;
    for (NSString *rel in [[fm enumeratorAtPath:overlay] allObjects])
    {
        NSString *s = [overlay stringByAppendingPathComponent:rel];
        BOOL dir = NO;
        if (![fm fileExistsAtPath:s isDirectory:&dir] || dir) continue;
        NSString *d = [view stringByAppendingPathComponent:rel];
        [fm createDirectoryAtPath:[d stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
        // в зеркале путь может быть ссылкой на папку оригинала — тогда заменяем её настоящей папкой
        [fm removeItemAtPath:d error:nil];
        symlink(s.fileSystemRepresentation, d.fileSystemRepresentation);
        NSString *lower = [[d stringByDeletingLastPathComponent] stringByAppendingPathComponent:rel.lastPathComponent.lowercaseString];
        if (![lower isEqualToString:d])
        {
            [fm removeItemAtPath:lower error:nil];
            symlink(rel.lastPathComponent.fileSystemRepresentation, lower.fileSystemRepresentation);
        }
        n++;
    }
    idelta_log(@"variant %@: view built, %d own files", id_, n);
    return view;
}

// Корень игры с учётом включённой версии (для старта и для лаунчера)
static NSString *idelta_variantRootOrNil(void)
{
    NSString *active = idelta_activeVariant();
    return active.length ? idelta_buildVariantView(active) : nil;
}

static void idelta_variantResult(NSDictionary *r)
{
    NSMutableDictionary *m = [[r mutableCopy] autorelease];
    m[@"list"] = idelta_variantList();
    NSData *json = [NSJSONSerialization dataWithJSONObject:m options:0 error:nil];
    idelta_js([NSString stringWithFormat:@"window.iDeltaVariant && window.iDeltaVariant(%@);", [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease]]);
}

static void idelta_variantStatus(NSString *text, double pct)
{
    idelta_variantResult(@{ @"busy": @YES, @"text": text, @"pct": @(pct) });
}

// POST синхронно (фоновый поток): тело -> JSON ответа
static NSDictionary *idelta_postJSON(NSString *url, NSData *body, NSString **error)
{
    __block NSData *result = nil;
    __block NSError *err = nil;
    __block NSInteger code = 0;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:600];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"content-type"];
    [[[NSURLSession sharedSession] uploadTaskWithRequest:req fromData:body ?: [NSData data] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        result = [d retain];
        err = [e retain];
        code = [r isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)r).statusCode : 0;
        dispatch_semaphore_signal(sem);
    }] resume];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    dispatch_release(sem);
    [result autorelease];
    [err autorelease];
    NSDictionary *j = result ? [NSJSONSerialization JSONObjectWithData:result options:0 error:nil] : nil;
    if (![j isKindOfClass:[NSDictionary class]]) j = nil;
    if (err || code != 200)
    {
        *error = err ? idelta_netError(err) : ([j[@"error"] isKindOfClass:[NSString class]] ? j[@"error"] : [NSString stringWithFormat:@"сервер ответил %ld", (long)code]);
        return nil;
    }
    return j ?: @{};
}

static NSDictionary *idelta_savedSteam(void);
static NSData *idelta_fetch(NSString *url, NSString **error);

// Создание версии из выбранной папки игры (фоновый поток)
static void idelta_createVariant(NSString *picked)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = picked;
    if (![fm fileExistsAtPath:[root stringByAppendingPathComponent:@"chapter1_windows"]])
        for (NSString *name in [fm contentsOfDirectoryAtPath:picked error:nil])
            if ([fm fileExistsAtPath:[[picked stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"chapter1_windows"]])
                { root = [picked stringByAppendingPathComponent:name]; break; }
    if (![fm fileExistsAtPath:[root stringByAppendingPathComponent:@"chapter1_windows"]])
        { idelta_variantResult(@{ @"error": @"это не папка DELTARUNE: внутри нет chapter1_windows" }); return; }
    NSString *err = nil;
    idelta_variantStatus(@"проверяю файлы…", 2);
    NSData *idx = idelta_fetch([IDELTA_SERVER stringByAppendingString:@"/patches/patches.json"], &err);
    NSDictionary *index = idx ? [NSJSONSerialization JSONObjectWithData:idx options:0 error:nil] : nil;
    NSArray *items = [index isKindOfClass:[NSDictionary class]] ? index[@"items"] : nil;
    if (items.count == 0) { idelta_variantResult(@{ @"error": err ?: @"сервер не отдал список" }); return; }

    // новая версия: id и имя (из папки перевода, если есть, иначе по имени папки)
    int k = 1;
    NSString *id_;
    do { id_ = [NSString stringWithFormat:@"v%d", k++]; } while ([fm fileExistsAtPath:[idelta_variantsDir() stringByAppendingPathComponent:id_]]);
    NSString *vdir = [idelta_variantsDir() stringByAppendingPathComponent:id_];
    NSString *overlay = [vdir stringByAppendingPathComponent:@"overlay"];
    [fm createDirectoryAtPath:overlay withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *title = idelta_translationInfo([root stringByAppendingPathComponent:@"lang"])[@"name"];
    if (title.length == 0 || [title isEqualToString:@"?"]) title = root.lastPathComponent;

    // 1. какие data.win изменены (не оригинал Steam и не тот, из которого собрана эта iDelta)
    NSMutableArray *convert = [NSMutableArray array];
    NSMutableDictionary *srcPath = [NSMutableDictionary dictionary], *target = [NSMutableDictionary dictionary];
    for (NSDictionary *it in items)
    {
        NSString *dir = [it[@"dir"] length] ? [root stringByAppendingPathComponent:it[@"dir"]] : root;
        NSString *path = [dir stringByAppendingPathComponent:@"data.win"];
        if (![fm fileExistsAtPath:path]) continue;
        NSString *sha = idelta_sha256(path);
        if (![sha isEqualToString:it[@"source"]] && ![sha isEqualToString:it[@"ported"] ?: @""])
        {
            [convert addObject:it[@"name"]];
            srcPath[it[@"name"]] = path;
            target[it[@"name"]] = it[@"target"];
        }
    }

    // 2. остальные файлы: копируем только отличающиеся от оригинала
    NSMutableArray *pairs = [NSMutableArray array];   // [папка Windows, путь в игре]
    [pairs addObject:@[ [root stringByAppendingPathComponent:@"mus"], @"games/mus" ]];
    [pairs addObject:@[ [root stringByAppendingPathComponent:@"lang"], @"games/lang" ]];
    for (int ch = 1; ch <= 5; ch++)
        [pairs addObject:@[ [root stringByAppendingPathComponent:[NSString stringWithFormat:@"chapter%d_windows", ch]], [NSString stringWithFormat:@"c%d/games", ch] ]];
    int copied = 0, checked = 0;
    for (NSArray *pr in pairs)
    {
        for (NSString *rel in [[fm enumeratorAtPath:pr[0]] allObjects])
        {
            NSString *s = [pr[0] stringByAppendingPathComponent:rel];
            BOOL dir = NO;
            if (![fm fileExistsAtPath:s isDirectory:&dir] || dir) continue;
            NSString *lower = rel.lastPathComponent.lowercaseString;
            if ([lower isEqualToString:@"data.win"] || [lower isEqualToString:@"data.orig.win"] || [rel hasPrefix:@"."]) continue;
            NSString *mapped = [pr[1] stringByAppendingPathComponent:rel];
            NSString *base = [s_xpRoot stringByAppendingPathComponent:mapped];
            unsigned long long ss = [[fm attributesOfItemAtPath:s error:nil] fileSize];
            NSDictionary *ba = [fm attributesOfItemAtPath:base error:nil];
            BOOL same = ba && [ba fileSize] == ss && (ss > 64 * 1024 * 1024 || [idelta_sha256(s) isEqualToString:idelta_sha256(base)]);
            if (++checked % 50 == 0) idelta_variantStatus([NSString stringWithFormat:@"сравниваю файлы: %d", checked], 5 + MIN(25.0, checked / 60.0));
            if (same) continue;
            NSString *d = [overlay stringByAppendingPathComponent:mapped];
            [fm createDirectoryAtPath:[d stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
            NSError *e = nil;
            if (![fm copyItemAtPath:s toPath:d error:&e]) { idelta_variantResult(@{ @"error": [NSString stringWithFormat:@"не удалось скопировать %@: %@", rel, e.localizedDescription] }); [fm removeItemAtPath:vdir error:nil]; return; }
            copied++;
        }
    }
    idelta_log(@"variant %@: %d of %d files differ, convert %@", id_, copied, checked, convert);

    // 3. изменённые главы — на сервер: загрузка, сборка, скачивание
    if (convert.count)
    {
        NSString *token = idelta_savedSteam()[@"token"];
        if (token.length == 0) { [fm removeItemAtPath:vdir error:nil]; idelta_variantResult(@{ @"error": @"для сборки изменённых глав нужен вход через Steam (Настройки → Steam)" }); return; }
        NSString *q = [NSString stringWithFormat:@"token=%@", token];
        NSDictionary *st = idelta_postJSON([NSString stringWithFormat:@"%@/convert/start?%@", IDELTA_SERVER, q],
            [NSJSONSerialization dataWithJSONObject:@{ @"names": convert, @"title": title } options:0 error:nil], &err);
        NSString *job = st[@"job"];
        if (job == nil) { [fm removeItemAtPath:vdir error:nil]; idelta_variantResult(@{ @"error": err ?: @"сервер не принял задание" }); return; }
        long long total = 0, sent = 0;
        for (NSString *n in convert) total += [[fm attributesOfItemAtPath:srcPath[n] error:nil] fileSize];
        for (NSString *n in convert)
        {
            NSString *base = [NSString stringWithFormat:@"%@/convert/upload/%%@?%@&job=%@&name=%@", IDELTA_SERVER, q, job, n];
            NSString *up = idelta_postJSON([NSString stringWithFormat:base, @"start"], nil, &err)[@"uploadId"];
            NSMutableArray *parts = [NSMutableArray array];
            NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:srcPath[n]];
            for (int part = 1; up && fh; part++)
            {
                @autoreleasepool
                {
                    NSData *chunk = [fh readDataOfLength:50 * 1024 * 1024];
                    if (chunk.length == 0) break;
                    NSDictionary *r = nil;
                    for (int attempt = 0; attempt < 4 && r == nil; attempt++)
                        r = idelta_postJSON([[NSString stringWithFormat:base, @"part"] stringByAppendingFormat:@"&uploadId=%@&part=%d", up, part], chunk, &err);
                    if (r[@"part"] == nil) { up = nil; break; }
                    [parts addObject:r[@"part"]];
                    sent += chunk.length;
                    idelta_variantStatus([NSString stringWithFormat:@"отправляю на сервер: %.0f из %.0f МБ", sent / 1048576.0, total / 1048576.0], 30 + 35.0 * sent / MAX(1, total));
                }
            }
            [fh closeFile];
            if (up == nil || idelta_postJSON([[NSString stringWithFormat:base, @"complete"] stringByAppendingFormat:@"&uploadId=%@", up],
                                             [NSJSONSerialization dataWithJSONObject:parts options:0 error:nil], &err) == nil)
                { [fm removeItemAtPath:vdir error:nil]; idelta_variantResult(@{ @"error": err ?: @"загрузка не удалась" }); return; }
        }
        if (idelta_postJSON([NSString stringWithFormat:@"%@/convert/run?%@&job=%@", IDELTA_SERVER, q, job], nil, &err) == nil)
            { [fm removeItemAtPath:vdir error:nil]; idelta_variantResult(@{ @"error": err }); return; }
        // ждём сборку (обычно 3–10 минут: очередь GitHub + UndertaleModTool)
        NSString *state = @"queued";
        for (int i = 0; i < 180 && ([state isEqualToString:@"queued"] || [state isEqualToString:@"running"]); i++)
        {
            [NSThread sleepForTimeInterval:10];
            NSData *sd = idelta_fetch([NSString stringWithFormat:@"%@/convert/status?%@&job=%@", IDELTA_SERVER, q, job], &err);
            NSDictionary *s = sd ? [NSJSONSerialization JSONObjectWithData:sd options:0 error:nil] : nil;
            if ([s isKindOfClass:[NSDictionary class]] && [s[@"state"] isKindOfClass:[NSString class]]) state = s[@"state"];
            if ([state isEqualToString:@"error"]) err = s[@"error"];
            idelta_variantStatus([NSString stringWithFormat:@"%@ (%d с)", [state isEqualToString:@"running"] ? @"сервер собирает главы…" : @"ждём очередь на сервере…", (i + 1) * 10], 65 + MIN(25.0, i / 3.0));
        }
        if (![state isEqualToString:@"done"]) { [fm removeItemAtPath:vdir error:nil]; idelta_variantResult(@{ @"error": [NSString stringWithFormat:@"сервер не собрал версию: %@", err ?: state] }); return; }
        for (NSString *n in convert)
        {
            idelta_variantStatus([NSString stringWithFormat:@"скачиваю %@…", n], 92);
            NSData *out = idelta_fetch([NSString stringWithFormat:@"%@/convert/out?%@&job=%@&name=%@", IDELTA_SERVER, q, job, n], &err);
            NSString *d = [overlay stringByAppendingPathComponent:target[n]];
            [fm createDirectoryAtPath:[d stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
            if (out == nil || ![out writeToFile:d atomically:YES]) { [fm removeItemAtPath:vdir error:nil]; idelta_variantResult(@{ @"error": err ?: @"не удалось сохранить главу" }); return; }
        }
        idelta_postJSON([NSString stringWithFormat:@"%@/convert/clear?%@&job=%@", IDELTA_SERVER, q, job], nil, &err);
    }
    if (copied == 0 && convert.count == 0) { [fm removeItemAtPath:vdir error:nil]; idelta_variantResult(@{ @"error": @"эта папка не отличается от уже установленной игры" }); return; }
    NSDictionary *meta = @{ @"name": title, @"files": @(copied), @"chapters": convert, @"time": @((long long)[NSDate date].timeIntervalSince1970) };
    [[NSJSONSerialization dataWithJSONObject:meta options:0 error:nil] writeToFile:[vdir stringByAppendingPathComponent:@"variant.json"] atomically:YES];
    idelta_log(@"variant %@ created: %@", id_, meta);
    idelta_variantResult(@{ @"done": @YES, @"name": title });
}

static void idelta_activateVariant(NSString *id_)
{
    NSString *f = [idelta_documents() stringByAppendingPathComponent:@"idelta_variant.txt"];
    if (id_.length == 0) [[NSFileManager defaultManager] removeItemAtPath:f error:nil];
    else [id_ writeToFile:f atomically:YES encoding:NSUTF8StringEncoding error:nil];
    // лаунчер открыт до старта движка — путь игры можно поменять сразу
    NSString *root = idelta_variantRootOrNil() ?: s_xpRoot;
    if (s_origBundlePath == NULL)
    {
        Method m = class_getInstanceMethod([NSBundle class], @selector(bundlePath));
        s_origBundlePath = method_setImplementation(m, (IMP)idelta_bundlePath);
    }
    [s_overridePath release];
    s_overridePath = [root copy];
    idelta_log(@"variant: %@ -> %@", id_.length ? id_ : @"original", root);
}

static void idelta_deleteVariant(NSString *id_)
{
    if (id_.length == 0 || [id_ containsString:@"/"] || [id_ containsString:@".."]) return;
    if ([idelta_activeVariant() isEqualToString:id_]) idelta_activateVariant(@"");
    [[NSFileManager defaultManager] removeItemAtPath:[idelta_variantsDir() stringByAppendingPathComponent:id_] error:nil];
}

@interface IDeltaVariantPicker : NSObject <UIDocumentPickerDelegate>
@end

@implementation IDeltaVariantPicker
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *url = urls.firstObject;
    if (url == nil) return;
    idelta_variantStatus(@"начинаю…", 1);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        idelta_createVariant(url.path);
        if (scoped) [url stopAccessingSecurityScopedResource];
    });
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker {}
@end

static void idelta_pickVariantFolder(void)
{
    static IDeltaVariantPicker *delegate = nil;
    if (delegate == nil) delegate = [[IDeltaVariantPicker alloc] init];
    UIDocumentPickerViewController *picker = [[[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[ @"public.folder" ] inMode:UIDocumentPickerModeOpen] autorelease];
    picker.delegate = delegate;
    UIViewController *top = [UIApplication sharedApplication].keyWindow.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    [top presentViewController:picker animated:YES completion:nil];
}

// ---- Статистика установок и отчёты об ошибках ----
// Номер установки — случайный, хранится в настройках приложения; по нему сервер считает установки и активных.
// Никаких личных данных: версия, вид сборки и (если есть вход Steam) токен — сервер покажет ник в /stats
static NSString *idelta_installId(void)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *id_ = [ud stringForKey:@"idelta_install_id"];
    if (id_.length != 16)
    {
        unsigned char b[8];
        arc4random_buf(b, sizeof(b));
        id_ = [NSString stringWithFormat:@"%02x%02x%02x%02x%02x%02x%02x%02x", b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]];
        [ud setObject:id_ forKey:@"idelta_install_id"];
    }
    return id_;
}

static NSString *idelta_appVersion(void)
{
    return [[NSString stringWithContentsOfFile:[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"idelta_version.txt"] encoding:NSUTF8StringEncoding error:nil]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

static void idelta_ping(void)
{
    NSString *token = idelta_savedSteam()[@"token"];
    NSString *u = [NSString stringWithFormat:@"%@/ping?id=%@&v=%@&kind=%@%@", IDELTA_SERVER, idelta_installId(), idelta_appVersion(), idelta_buildKind(),
                   token ? [@"&token=" stringByAppendingString:token] : @""];
    [[[NSURLSession sharedSession] dataTaskWithURL:[NSURL URLWithString:u]] resume];
}

static NSString *idelta_deviceModel(void)
{
    struct utsname u;
    uname(&u);
    return [NSString stringWithFormat:@"%s, iOS %@", u.machine, [UIDevice currentDevice].systemVersion];
}

// Конец текстового файла (последние max байт) — для отчёта
static NSString *idelta_tail(NSString *path, unsigned long long max)
{
    NSFileHandle *h = [NSFileHandle fileHandleForReadingAtPath:path];
    if (h == nil) return @"(нет файла)";
    unsigned long long size = [h seekToEndOfFile];
    [h seekToFileOffset:size > max ? size - max : 0];
    NSData *d = [h readDataToEndOfFile];
    [h closeFile];
    NSString *s = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease];
    if (s == nil) s = [[[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] autorelease];
    return s ?: @"";
}

static void idelta_sendReport(NSString *text)
{
    NSString *docs = idelta_documents();
    NSString *extra = [NSString stringWithFormat:@"игра %@%@ · перевод: %@ · версия игры: %@",
                       idelta_installedGameVersion().length ? idelta_installedGameVersion() : @"в приложении",
                       idelta_ownFilesInstall() ? @" (свои файлы)" : @"",
                       idelta_translationName().length ? idelta_translationName() : @"нет",
                       idelta_activeVariant().length ? idelta_activeVariant() : @"оригинал"];
    NSDictionary *r = @{ @"text": text ?: @"", @"install": idelta_installId(), @"version": idelta_appVersion(), @"kind": idelta_buildKind(),
                         @"device": idelta_deviceModel(), @"extra": extra,
                         @"log": idelta_tail([docs stringByAppendingPathComponent:@"idelta_native_log.txt"], 400 * 1024),
                         @"chapterLog": idelta_tail([docs stringByAppendingPathComponent:@"ios_chapter_log.txt"], 100 * 1024) };
    NSString *token = idelta_savedSteam()[@"token"];
    NSString *u = [IDELTA_SERVER stringByAppendingFormat:@"/report%@", token ? [@"?token=" stringByAppendingString:token] : @""];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err = nil;
        NSDictionary *res = idelta_postJSON(u, [NSJSONSerialization dataWithJSONObject:r options:0 error:nil], &err);
        idelta_log(@"bug report sent: %@", res ? @"ok" : err);
        NSDictionary *out = res ? @{ @"ok": @YES } : @{ @"error": err ?: @"не удалось отправить" };
        NSData *json = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
        idelta_js([NSString stringWithFormat:@"window.iDeltaReport && window.iDeltaReport(%@);", [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease]]);
    });
}

// ---- Авто-бэкап сохранений в облако ----
// Когда приложение уходит в фон (и при запуске — за прошлую игру), если сохранения изменились, они уходят на
// сервер как приватные «🔄 Авто-бэкап» (нужен вход Steam). Хранится один, последний: сервер заменяет прошлый.
// Восстановить — «Сохранения» → «Мои сохранения» → «Импорт». Выключается в Настройках
static BOOL idelta_autoBackupOn(void)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    return [ud objectForKey:@"idelta_autobackup"] == nil ? YES : [ud boolForKey:@"idelta_autobackup"];
}

static BOOL idelta_isGameSave(NSString *name)
{
    return [name hasPrefix:@"filech"] || [name isEqualToString:@"dr.ini"] || ([name hasPrefix:@"config_"] && [name hasSuffix:@".ini"]);
}

static void idelta_autoBackup(NSString *why)
{
    if (!idelta_autoBackupOn()) return;
    NSString *token = idelta_savedSteam()[@"token"];
    if (token.length == 0) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *docs = idelta_documents();
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    NSMutableString *sig = [NSMutableString string];
    BOOL hasChapter = NO;
    for (NSString *name in [[fm contentsOfDirectoryAtPath:docs error:nil] sortedArrayUsingSelector:@selector(compare:)])
    {
        if (!idelta_isGameSave(name)) continue;
        NSString *p = [docs stringByAppendingPathComponent:name];
        NSDictionary *a = [fm attributesOfItemAtPath:p error:nil];
        [sig appendFormat:@"%@:%llu:%.0f;", name, [a fileSize], [[a fileModificationDate] timeIntervalSince1970]];
        NSData *d = [NSData dataWithContentsOfFile:p];
        if (d) files[name] = [d base64EncodedStringWithOptions:0];
        if ([name hasPrefix:@"filech"]) hasChapter = YES;
    }
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (!hasChapter || [sig isEqualToString:[ud stringForKey:@"idelta_backup_sig"] ?: @""]) return;
    NSDateFormatter *df = [[[NSDateFormatter alloc] init] autorelease];
    df.dateFormat = @"dd.MM HH:mm";
    NSString *title = [NSString stringWithFormat:@"🔄 Авто-бэкап · %@", [df stringFromDate:[NSDate date]]];
    NSData *body = [NSJSONSerialization dataWithJSONObject:@{ @"title": title, @"files": files, @"auto": @YES } options:0 error:nil];
    NSString *u = [NSString stringWithFormat:@"%@/saves/upload?token=%@", IDELTA_SERVER, token];
    UIApplication *app = [UIApplication sharedApplication];
    __block UIBackgroundTaskIdentifier bg = [app beginBackgroundTaskWithName:@"idelta-backup" expirationHandler:^{
        [app endBackgroundTask:bg];
        bg = UIBackgroundTaskInvalid;
    }];
    NSString *sigCopy = [[sig copy] autorelease];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *err = nil;
        NSDictionary *r = idelta_postJSON(u, body, &err);
        if (r) [ud setObject:sigCopy forKey:@"idelta_backup_sig"];
        if (r) [ud setDouble:[NSDate date].timeIntervalSince1970 forKey:@"idelta_backup_time"];
        idelta_log(@"auto backup (%@): %@", why, r ? @"ok" : err);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (bg != UIBackgroundTaskInvalid) { [app endBackgroundTask:bg]; bg = UIBackgroundTaskInvalid; }
        });
    });
}

static void idelta_watchAutoBackup(void)
{
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
                                                  usingBlock:^(NSNotification *n) { idelta_autoBackup(@"background"); }];
    // сохранения прошлой игры (если приложение тогда закрыли, не уходя в фон) — через пару секунд после запуска
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ idelta_autoBackup(@"launch"); });
}

@interface IDeltaLauncher : NSObject <WKScriptMessageHandler>
@end

@implementation IDeltaLauncher

- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)message
{
    NSDictionary *msg = [message.body isKindOfClass:[NSDictionary class]] ? message.body : nil;
    NSString *cmd = msg[@"cmd"];
    if ([cmd isEqualToString:@"ready"])
        idelta_sendLauncherInit(message.webView);
    else if ([cmd isEqualToString:@"set"])
    {
        NSString *key = msg[@"key"];
        id value = msg[@"value"];
        if ([key isEqualToString:@"uilang"])
            [[NSString stringWithFormat:@"%@", value] writeToFile:[idelta_documents() stringByAppendingPathComponent:@"idelta_uilang.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        else if ([key isEqualToString:@"lang"])
        {
            [[NSString stringWithFormat:@"%@", value] writeToFile:[idelta_documents() stringByAppendingPathComponent:@"idelta_lang.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        else if (idelta_launcherKeys()[key] != nil)
        {
            NSMutableArray *lines = idelta_layoutLines();
            lines[[idelta_launcherKeys()[key] intValue]] = [NSString stringWithFormat:@"%d", [value intValue]];
            NSString *text = [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
            [text writeToFile:[idelta_documents() stringByAppendingPathComponent:@"tc_layout.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        idelta_log(@"launcher: %@ = %@", key, value);
    }
    else if ([cmd isEqualToString:@"play"])
        idelta_closeLauncher();
    else if ([cmd isEqualToString:@"playChapter"])
    {
        // сразу в главу, минуя меню выбора глав: движок ещё не стартовал (кадры стоят, пока открыт лаунчер),
        // поэтому достаточно направить bundlePath в папку главы — как при переходе из меню
        int ch = [msg[@"chapter"] intValue];
        if (s_engineStarted && ch >= 1 && ch <= 5)
        {
            // лаунчер открыт поверх уже идущей игры: смена главы — обычным путём, через перезапуск (как из меню глав)
            [[NSString stringWithFormat:@"%d", ch] writeToFile:idelta_requestFile() atomically:YES encoding:NSUTF8StringEncoding error:nil];
            idelta_log(@"play chapter %d: engine running, switching via restart", ch);
            idelta_closeLauncher();
            return;
        }
        NSString *base = s_overridePath ?: s_xpRoot;   // корень игры: оригинал или включённая «версия игры»
        NSString *dir = [base stringByAppendingPathComponent:[NSString stringWithFormat:@"c%d", ch]];
        if (ch < 1 || ch > 5 || ![[NSFileManager defaultManager] fileExistsAtPath:[dir stringByAppendingPathComponent:@"games/game.ios"]])
        {
            idelta_log(@"play chapter %d: no data at %@", ch, dir);
            idelta_closeLauncher();
            return;
        }
        [[NSFileManager defaultManager] removeItemAtPath:[idelta_documents() stringByAppendingPathComponent:@"idelta_params.txt"] error:nil];
        if (s_origBundlePath == NULL)
        {
            Method m = class_getInstanceMethod([NSBundle class], @selector(bundlePath));
            s_origBundlePath = method_setImplementation(m, (IMP)idelta_bundlePath);
        }
        [s_overridePath release];
        s_overridePath = [dir copy];
        idelta_log(@"play chapter %d directly: %@", ch, dir);
        if (ch == 4)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ idelta_enableMicrophone(); });
        idelta_closeLauncher();
    }
    else if ([cmd isEqualToString:@"steamLogin"] || [cmd isEqualToString:@"updateGame"])
        idelta_steamLogin();
    else if ([cmd isEqualToString:@"http"] && [msg[@"url"] isKindOfClass:[NSString class]])
    {
        // запрос страницы лаунчера к нашему серверу — через приложение (локальной странице iOS сеть не даёт)
        NSString *url = msg[@"url"];
        id reqId = msg[@"id"] ?: @0;
        if (![url hasPrefix:[IDELTA_SERVER stringByAppendingString:@"/"]])
            return;
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
        if ([msg[@"body"] isKindOfClass:[NSString class]])
        {
            // POST с JSON (письмо в почту и т.п.)
            req.HTTPMethod = @"POST";
            req.HTTPBody = [msg[@"body"] dataUsingEncoding:NSUTF8StringEncoding];
            [req setValue:@"application/json" forHTTPHeaderField:@"content-type"];
        }
        [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            NSString *body = data && !err ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] : nil;
            if (err) idelta_log(@"http %@: %@", url, err.localizedDescription);
            idelta_js([NSString stringWithFormat:@"window.iDeltaHttp(%@, %@);", reqId, body ? idelta_jsString(body) : @"null"]);
        }] resume];
    }
    else if ([cmd isEqualToString:@"autobackup"])
    {
        [[NSUserDefaults standardUserDefaults] setBool:[msg[@"on"] boolValue] forKey:@"idelta_autobackup"];
        if ([msg[@"on"] boolValue]) idelta_autoBackup(@"enabled");
    }
    else if ([cmd isEqualToString:@"report"])
        idelta_sendReport([msg[@"text"] isKindOfClass:[NSString class]] ? msg[@"text"] : @"");
    else if ([cmd isEqualToString:@"createVariant"])
        idelta_pickVariantFolder();
    else if ([cmd isEqualToString:@"activateVariant"])
    {
        idelta_activateVariant([msg[@"id"] isKindOfClass:[NSString class]] ? msg[@"id"] : @"");
        idelta_variantResult(@{});
    }
    else if ([cmd isEqualToString:@"deleteVariant"] && [msg[@"id"] isKindOfClass:[NSString class]])
    {
        idelta_deleteVariant(msg[@"id"]);
        idelta_variantResult(@{});
    }
    else if ([cmd isEqualToString:@"setIcon"])
    {
        // значок приложения: "" — обычный, иначе имя из CFBundleAlternateIcons (кладёт pack_ipa.py)
        NSString *name = [msg[@"name"] isKindOfClass:[NSString class]] && [msg[@"name"] length] ? msg[@"name"] : nil;
        UIApplication *app = [UIApplication sharedApplication];
        if (app.supportsAlternateIcons)
            [app setAlternateIconName:name completionHandler:^(NSError *error) {
                idelta_log(@"icon -> %@ (%@)", name ?: @"classic", error ? error.localizedDescription : @"ok");
                dispatch_async(dispatch_get_main_queue(), ^{
                    idelta_js([NSString stringWithFormat:@"window.iDeltaIcon && window.iDeltaIcon(%@, %@);",
                               error ? @"false" : @"true", name ? [NSString stringWithFormat:@"\"%@\"", name] : @"\"\""]);
                });
            }];
    }    else if ([cmd isEqualToString:@"verifyGame"])
        idelta_verifyGame();
    else if ([cmd isEqualToString:@"repairGame"])
    {
        // испорченные части -> заново через обычную установку (вход Steam проверяется там же)
        if (idelta_markBrokenParts())
            idelta_steamLogin();
    }
    else if ([cmd isEqualToString:@"trollUpdate"])
    {
        // TrollStore ставит .ipa по ссылке apple-magnifier://install?url=… (личная сборка — по ключу, сервер отдаёт последнюю)
        NSString *key = idelta_updateKey();
        NSString *ipaUrl = key.length > 0
            ? [NSString stringWithFormat:@"%@/update/latest?key=%@&kind=%@", IDELTA_SERVER, key, idelta_buildKind()]
            : [IDELTA_SERVER stringByAppendingString:@"/update/public/ipa"];
        NSString *enc = [ipaUrl stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]];
        NSURL *u = [NSURL URLWithString:[@"apple-magnifier://install?url=" stringByAppendingString:enc]];
        idelta_log(@"trollstore update: %@", key.length > 0 ? @"private" : @"public");
        [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    }
    else if ([cmd isEqualToString:@"downloadIpa"])
        idelta_downloadIpa([msg[@"version"] isKindOfClass:[NSString class]] ? msg[@"version"] : @"");
    else if ([cmd isEqualToString:@"openUpdate"])
    {
        // новая сборка приложения по воздуху: iOS спросит «… хочет установить iDelta»
        NSString *key = [[NSString stringWithContentsOfFile:[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"idelta_update_key.txt"] encoding:NSUTF8StringEncoding error:nil] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *manifest = key.length > 0
            ? [NSString stringWithFormat:@"%@/update/manifest.plist?key=%@&kind=%@", IDELTA_SERVER, key, idelta_buildKind()]
            : [IDELTA_SERVER stringByAppendingString:@"/update/public/manifest.plist"];
        NSString *u = [@"itms-services://?action=download-manifest&url=" stringByAppendingString:[manifest stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]]];
        idelta_log(@"open update: %@", key.length > 0 ? @"private" : @"public");
        [[UIApplication sharedApplication] openURL:[NSURL URLWithString:u] options:@{} completionHandler:nil];
    }
    else if ([cmd isEqualToString:@"steamLogout"])
    {
        [[NSFileManager defaultManager] removeItemAtPath:idelta_steamFile() error:nil];
        idelta_log(@"steam logout");
    }
    else if ([cmd isEqualToString:@"openURL"] && [msg[@"url"] isKindOfClass:[NSString class]])
    {
        NSURL *u = [NSURL URLWithString:msg[@"url"]];
        if ([u.scheme isEqualToString:@"https"])
            [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    }
    else if ([cmd isEqualToString:@"copy"] && [msg[@"text"] isKindOfClass:[NSString class]])
        [UIPasteboard generalPasteboard].string = msg[@"text"];
    else if ([cmd isEqualToString:@"savesUpload"])
        idelta_savesUpload([msg[@"title"] isKindOfClass:[NSString class]] ? msg[@"title"] : @"", [msg[@"private"] boolValue]);
    else if ([cmd isEqualToString:@"savesImport"] && [msg[@"id"] isKindOfClass:[NSString class]])
        idelta_savesImport(msg[@"id"]);
    else if ([cmd isEqualToString:@"pickTranslation"])
    {
        if (!idelta_gameDownloaded())
            idelta_translationResult(nil, @"Свой перевод ставится в скачанную игру (публичная iDelta).");
        else
            idelta_pickTranslation([msg[@"folder"] boolValue]);
    }
    else if ([cmd isEqualToString:@"activateTranslation"])
    {
        // "" — оригинал (английский) без перевода; установленные остаются в списке
        idelta_activateTranslation([msg[@"id"] isKindOfClass:[NSString class]] ? msg[@"id"] : @"");
        idelta_translationResult(idelta_translationName(), nil);
    }
    else if ([cmd isEqualToString:@"deleteTranslation"] && [msg[@"id"] isKindOfClass:[NSString class]])
    {
        idelta_deleteTranslation(msg[@"id"]);
        idelta_translationResult(idelta_translationName(), nil);
    }
    else if ([cmd isEqualToString:@"pickArchive"])
        idelta_pickGameFolder();   // своя папка DELTARUNE из Steam -> патчи на телефоне
    else if ([cmd isEqualToString:@"openSaves"])
    {
        // «Файлы» сразу в папке сохранений iDelta (Documents приложения)
        NSString *path = [idelta_documents() stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]];
        NSURL *url = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:path]];
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:^(BOOL ok) {
            idelta_log(@"launcher: open saves folder -> %d", ok);
        }];
    }
}

@end

static void idelta_showLauncher(void)
{
    NSString *page = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"launcher.html"];
    if (s_launcherVisible || ![[NSFileManager defaultManager] fileExistsAtPath:page])
        return;
    s_launcherVisible = YES;
    // Игра за лаунчером продолжает работать (так меню сразу готово по «Играть»), но без звука:
    // клавиша 252 -> touch_extras.gml ставит громкость 0
    _IO_myKeyDown[IDELTA_KEY_BACKGROUND] = 1;
    __block BOOL animateIn = NO;
    if (s_launcherView != nil)
    {
        // повторный показ («Выйти» в выборе глав): свежие сохранения и настройки, плавное появление;
        // ещё 0.3 с кадры идут, чтобы игра заглушила музыку, потом замирают (idelta_drawView)
        s_launcherMuteUntil = CACurrentMediaTime() + 0.3;
        idelta_holdEngineFrames();
        idelta_sendLauncherInit(s_launcherView);
        s_launcherView.alpha = 0;
        s_launcherView.transform = CGAffineTransformMakeScale(1.04, 1.04);
        animateIn = YES;
        idelta_log(@"launcher shown again");
    }
    // Окно движка появляется не сразу: ждём его и держим страницу поверх всего
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
        if (!s_launcherVisible)
        {
            [timer invalidate];
            return;
        }
        UIWindow *win = [UIApplication sharedApplication].keyWindow;
        if (win == nil)
            return;
        if (s_engineView == nil)
            idelta_engineView(win);
        if (s_launcherView == nil)
        {
            WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
            [cfg.userContentController addScriptMessageHandler:[[[IDeltaLauncher alloc] init] autorelease] name:@"idelta"];
            s_launcherView = [[WKWebView alloc] initWithFrame:win.bounds configuration:cfg];  // MRC: живёт всегда
            [cfg release];
            s_launcherView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            s_launcherView.opaque = YES;
            s_launcherView.backgroundColor = [UIColor blackColor];
            s_launcherView.scrollView.scrollEnabled = NO;
            s_launcherView.scrollView.bounces = NO;
            if (@available(iOS 11.0, *))
                s_launcherView.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
            NSURL *url = [NSURL fileURLWithPath:page];
            [s_launcherView loadFileURL:url allowingReadAccessToURL:[url URLByDeletingLastPathComponent]];
            idelta_log(@"launcher shown");
        }
        if (s_launcherView.superview != win)
        {
            s_launcherView.frame = win.bounds;
            [win addSubview:s_launcherView];
        }
        // поверх движка, но НЕ поверх системных окон (вход через Steam и т.п.): они открываются в этом же окне,
        // и лаунчер, поднятый наверх, закрывал страницу входа — казалось, что «ничего не происходит»
        if (win.rootViewController.presentedViewController == nil)
            [win bringSubviewToFront:s_launcherView];
        if (animateIn)
        {
            animateIn = NO;
            [UIView animateWithDuration:0.4 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
                s_launcherView.alpha = 1;
                s_launcherView.transform = CGAffineTransformIdentity;
            } completion:nil];
        }
    }];
}
static void idelta_watchExtras(void)
{
    __block int ticks = 0;
    idelta_watchPause();
    idelta_writeBattery();
    // «Выйти» в выборе глав -> лаунчер (ios_to_launcher в ios_chapters.gml)
    NSString *lreq = [[idelta_documents() stringByAppendingPathComponent:@"idelta_launcher.txt"] retain];
    [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:lreq])
        {
            [[NSFileManager defaultManager] removeItemAtPath:lreq error:nil];
            idelta_showLauncher();
        }
    }];
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        s_hapticsOn = idelta_readFlag(@"idelta_haptics.txt", NO);
        s_pauseOn = idelta_readFlag(@"idelta_pause.txt", NO);
        NSString *gp = [NSString stringWithContentsOfFile:[idelta_documents() stringByAppendingPathComponent:@"idelta_gamepad.txt"] encoding:NSUTF8StringEncoding error:nil];
        float on = 1, ss = 1, ts = 1;
        if (gp != nil && sscanf(gp.UTF8String, "%f %f %f", &on, &ss, &ts) >= 1)
        {
            s_padEnabled = on > 0;
            s_stickSens = MAX(0.25f, MIN(3.0f, ss));
            s_tpSens = MAX(0.25f, MIN(3.0f, ts));
        }
        idelta_saveScreenshot();
        idelta_handleSavesCommand();
        idelta_writeSafeArea();

        if (++ticks % 40 == 0)  // раз в 20 секунд
        {
            idelta_writeBattery();
            // диагностика: сколько файлов сейчас открыто (первые 5 минут)
            if (ticks <= 600)
            {
                int open_fds = 0;
                for (int fd = 0; fd < 4096; fd++)
                    if (fcntl(fd, F_GETFD) != -1)
                        open_fds++;
                idelta_log(@"open files now: %d", open_fds);
            }
        }
    }];
    [NSTimer scheduledTimerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *timer) {
        idelta_padCursorTick();
    }];
}

// ---- Сенсорные кнопки и стрелки как настоящая клавиатура ----
// Игра (GML) пишет раскладку в Documents/idelta_buttons.txt (GUI-пиксели):
//   "1 gw gh  zx zy zr  xx xy xr  cx cy cr  jx jy jr mode"   (mode: 0 — джойстик, 1 — стрелочки)
//   или "0", когда кнопки скрыты / открыто меню.
// Касания ловим прямо в UIKit — сразу, а не раз в кадр игры — и пишем в _IO_myKeyDown, как физическая
// клавиатура. Короткий тап держим нажатым минимум 60 мс, чтобы его гарантированно увидел кадр игры (30 к/с)

// Слоты клавиш: 0-2 — Z, X, C; 3-6 — стрелки вверх, вниз, влево, вправо
static int s_nativeKeys[7] = { 'Z', 'X', 'C', 38, 40, 37, 39 };  // 0-2 переназначаются из idelta_buttons.txt
static BOOL s_nativeEnabled = NO;
static BOOL s_nativeJoyEnabled = NO;
static BOOL s_nativeDpad = NO;
static float s_nativeAX = 1, s_nativeBXo = 0, s_nativeAY = 1, s_nativeBYo = 0;  // raw -> GUI
// s_engineView (вид движка) объявлен выше, у паузы при сворачивании

// Вид, в координатах которого движок считает касания (см. -[EAGLView touchesBegan:])
static UIView *idelta_engineView(UIView *root)
{
    if (s_engineView != nil)
        return s_engineView;
    Class cls = NSClassFromString(@"EAGLView");
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count > 0)
    {
        UIView *v = queue[0];
        [queue removeObjectAtIndex:0];
        if (cls != nil && [v isKindOfClass:cls])
        {
            s_engineView = v;
            idelta_log(@"engine view found, scale %.1f, bounds %.0fx%.0f", v.contentScaleFactor, v.bounds.size.width, v.bounds.size.height);
            return v;
        }
        [queue addObjectsFromArray:v.subviews];
    }
    return root;
}
static float s_nativeBX[3], s_nativeBY[3], s_nativeBR[3];
static float s_nativeJX = 0, s_nativeJY = 0, s_nativeJR = 0;
static int s_nativeCount[7];              // сколько пальцев сейчас держат клавишу
static CFTimeInterval s_nativeDownAt[7];  // когда клавишу нажали
// касание -> состояние: биты 0-2 — номер кнопки + 1, биты 3-6 — стрелки, бит 7 — палец управляет джойстиком
static NSMapTable *s_nativeTouchKeys = nil;

enum { IDELTA_STATE_JOY_OWNER = 1 << 7 };

static void idelta_loadNativeButtons(void)
{
    NSString *path = [idelta_documents() stringByAppendingPathComponent:@"idelta_buttons.txt"];
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    // "1 ax bx ay by  zx zy zr  xx xy xr  cx cy cr  jx jy jr mode": gui = a * raw + b, raw — как у движка
    // дальше k1 k2 k3 — коды клавиш трёх кнопок (переназначение в «Настройках порта» → «Кнопки»)
    float v[21] = { 0 };
    int n = s ? sscanf(s.UTF8String, "%f %f %f %f %f %f %f %f %f %f %f %f %f %f %f %f %f %f %f %f %f",
                       &v[0], &v[1], &v[2], &v[3], &v[4], &v[5], &v[6], &v[7], &v[8], &v[9], &v[10],
                       &v[11], &v[12], &v[13], &v[14], &v[15], &v[16], &v[17], &v[18], &v[19], &v[20]) : 0;
    BOOL enabled = (n >= 14 && v[0] > 0 && v[1] > 0 && v[3] > 0);
    BOOL joy = enabled && n >= 18 && v[16] > 0;
    if (enabled)
    {
        s_nativeAX = v[1];
        s_nativeBXo = v[2];
        s_nativeAY = v[3];
        s_nativeBYo = v[4];
        for (int b = 0; b < 3; b++)
        {
            s_nativeBX[b] = v[5 + b * 3];
            s_nativeBY[b] = v[6 + b * 3];
            s_nativeBR[b] = v[7 + b * 3];
        }
    }
    if (joy)
    {
        s_nativeJX = v[14];
        s_nativeJY = v[15];
        s_nativeJR = v[16];
        s_nativeDpad = v[17] > 0;
    }
    if (enabled && n >= 21)
    {
        for (int b = 0; b < 3; b++)
        {
            int key = (int)v[18 + b];
            // клавишу сменили — старую отпускаем, чтобы не «залипла»
            if (key > 0 && key < 249 && key != s_nativeKeys[b])
            {
                if (s_nativeCount[b] > 0)
                    _IO_myKeyDown[s_nativeKeys[b]] = 0;
                s_nativeCount[b] = 0;
                s_nativeKeys[b] = key;
            }
        }
    }
    if (enabled != s_nativeEnabled || joy != s_nativeJoyEnabled)
        idelta_log(@"native buttons: %@, arrows: %@", enabled ? @"on" : @"off",
                   joy ? (s_nativeDpad ? @"d-pad" : @"joystick") : @"off");
    s_nativeEnabled = enabled;
    s_nativeJoyEnabled = joy;
}

static void idelta_nativeKey(int k, BOOL down)
{
    if (down)
    {
        if (s_nativeCount[k]++ == 0)
        {
            s_nativeDownAt[k] = CACurrentMediaTime();
            _IO_myKeyDown[s_nativeKeys[k]] = 1;
            idelta_haptic();
        }
        return;
    }
    if (s_nativeCount[k] <= 0 || --s_nativeCount[k] > 0)
        return;
    double held = CACurrentMediaTime() - s_nativeDownAt[k];
    CFTimeInterval downAt = s_nativeDownAt[k];
    double wait = MAX(0.0, 0.06 - held);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        // за это время могли нажать снова — тогда не отпускаем
        if (s_nativeCount[k] == 0 && s_nativeDownAt[k] == downAt)
            _IO_myKeyDown[s_nativeKeys[k]] = 0;
    });
}

// Стрелки по направлению от центра: биты 0 — вверх, 1 — вниз, 2 — влево, 3 — вправо.
// 0.38 ~ sin(22.5°): восемь секторов, по диагонали зажаты две стрелки (как в GML-джойстике)
static int idelta_arrowMask(float dx, float dy, float deadzone)
{
    float len = hypotf(dx, dy);
    if (len < deadzone || len <= 0)
        return 0;
    float nx = dx / len, ny = dy / len;
    int m = 0;
    if (ny < -0.38f) m |= 1;
    if (ny > 0.38f) m |= 2;
    if (nx < -0.38f) m |= 4;
    if (nx > 0.38f) m |= 8;
    return m;
}

@interface IDeltaKeyRecognizer : UIGestureRecognizer
@end

@implementation IDeltaKeyRecognizer

// Новое состояние касания. began — касание только началось (тогда решаем, берёт ли оно джойстик)
- (int)stateForTouch:(UITouch *)t previous:(int)prev began:(BOOL)began
{
    if (!s_nativeEnabled || self.view == nil || s_launcherVisible)
        return 0;
    // Точно как движок: точка в его виде × масштаб, округлённая до целого (g_MousePosX/Y),
    // затем перевод в GUI, который игра сама вычислила по настоящим касаниям
    UIView *ev = idelta_engineView(self.view);
    CGPoint p = [t locationInView:ev];
    float scale = ev.contentScaleFactor;
    float gx = s_nativeAX * (float)(int)(p.x * scale) + s_nativeBXo;
    float gy = s_nativeAY * (float)(int)(p.y * scale) + s_nativeBYo;

    if (s_nativeJoyEnabled)
    {
        float dx = gx - s_nativeJX, dy = gy - s_nativeJY;
        if (s_nativeDpad)
        {
            // крестовина: любое касание в её квадрате
            if (fabsf(dx) <= s_nativeJR * 1.15f && fabsf(dy) <= s_nativeJR * 1.15f)
                return idelta_arrowMask(dx, dy, s_nativeJR * 0.18f) << 3;
        }
        else
        {
            // джойстик держит палец, который начал касание рядом с ним, куда бы тот ни уехал
            BOOL owner = began ? (hypotf(dx, dy) < s_nativeJR * 1.6f) : ((prev & IDELTA_STATE_JOY_OWNER) != 0);
            if (owner)
                return IDELTA_STATE_JOY_OWNER | (idelta_arrowMask(dx, dy, s_nativeJR * 0.3f) << 3);
        }
    }

    int best = -1;
    float bestd = 1e9f;
    for (int b = 0; b < 3; b++)
    {
        float d = hypotf(gx - s_nativeBX[b], gy - s_nativeBY[b]);
        if (d < s_nativeBR[b] && d < bestd)
        {
            best = b;
            bestd = d;
        }
    }
    return best + 1;  // 0 — ни одной кнопки
}

// Нажимаем/отпускаем только то, что изменилось
- (void)applyState:(int)state forTouch:(UITouch *)t
{
    NSNumber *old = [s_nativeTouchKeys objectForKey:t];
    int prev = old ? old.intValue : 0;
    if (prev == state)
        return;
    int prevButton = (prev & 7) - 1, newButton = (state & 7) - 1;
    if (prevButton != newButton)
    {
        if (prevButton >= 0) idelta_nativeKey(prevButton, NO);
        if (newButton >= 0) idelta_nativeKey(newButton, YES);
    }
    int prevArrows = (prev >> 3) & 15, newArrows = (state >> 3) & 15;
    for (int a = 0; a < 4; a++)
    {
        BOOL was = (prevArrows >> a) & 1, now = (newArrows >> a) & 1;
        if (was && !now) idelta_nativeKey(3 + a, NO);
        if (!was && now) idelta_nativeKey(3 + a, YES);
    }
    [s_nativeTouchKeys setObject:@(state) forKey:t];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    for (UITouch *t in touches)
        [self applyState:[self stateForTouch:t previous:0 began:YES] forTouch:t];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    // можно скользить пальцем с кнопки на кнопку и вести джойстик/крестовину
    for (UITouch *t in touches)
    {
        NSNumber *old = [s_nativeTouchKeys objectForKey:t];
        [self applyState:[self stateForTouch:t previous:(old ? old.intValue : 0) began:NO] forTouch:t];
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    for (UITouch *t in touches)
    {
        [self applyState:0 forTouch:t];
        [s_nativeTouchKeys removeObjectForKey:t];
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    [self touchesEnded:touches withEvent:event];
}

// Распознаватель ничего не «распознаёт» и никому не мешает: касания идут дальше в игру как обычно
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other { return NO; }

@end

static void idelta_watchNativeButtons(void)
{
    // alloc/init, а не фабричный метод: проект собирается без ARC, и autorelease-объект в статической
    // переменной освободился бы сразу (из-за этого v21 падала при первом же касании).
    // Ключи — сами касания по адресу; убираем их в touchesEnded/Cancelled
    s_nativeTouchKeys = [[NSMapTable alloc] initWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                                  valueOptions:NSPointerFunctionsStrongMemory
                                                      capacity:8];
    idelta_loadNativeButtons();
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        idelta_loadNativeButtons();
        // распознаватель на каждом окне (окно движка создаётся не сразу)
        for (UIWindow *window in [UIApplication sharedApplication].windows)
        {
            BOOL has = NO;
            for (UIGestureRecognizer *g in window.gestureRecognizers)
                if ([g isKindOfClass:[IDeltaKeyRecognizer class]])
                    has = YES;
            if (!has)
            {
                IDeltaKeyRecognizer *r = [[IDeltaKeyRecognizer alloc] initWithTarget:nil action:nil];
                r.cancelsTouchesInView = NO;
                r.delaysTouchesBegan = NO;
                r.delaysTouchesEnded = NO;
                [window addGestureRecognizer:r];
                idelta_log(@"native key recognizer attached to window %@", NSStringFromClass([window class]));
            }
        }
    }];
}

// ---- Авто-перезапуск при смене главы (только джейлбрейк/TrollStore, включается в «Настройках порта») ----
// Приложение не может открыть само себя, поэтому перед выходом запускаем свою же копию с ключом
// --idelta-relaunch: она ждёт, пока мы закроемся, и открывает приложение снова. Без нужных прав
// (обычная установка) posix_spawn не пройдёт — тогда просто выходим, как раньше

static BOOL idelta_autoRelaunchEnabled(void)
{
    NSString *path = [idelta_documents() stringByAppendingPathComponent:@"idelta_relaunch.txt"];
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    return s != nil && [s intValue] == 1;
}

static BOOL idelta_spawnRelauncher(void)
{
    char exe[PATH_MAX];
    uint32_t size = sizeof(exe);
    if (_NSGetExecutablePath(exe, &size) != 0)
        return NO;
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"com.nullfmc.deltarune";
    NSString *log = [idelta_documents() stringByAppendingPathComponent:@"idelta_native_log.txt"];
    char pid[16];
    snprintf(pid, sizeof(pid), "%d", getpid());
    char *args[] = { exe, (char *)"--idelta-relaunch", pid, (char *)bid.UTF8String, (char *)log.fileSystemRepresentation, NULL };
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
#ifdef POSIX_SPAWN_SETSID
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSID);  // помощник не должен закрыться вместе с нами
#endif
    pid_t child = 0;
    int err = posix_spawn(&child, exe, NULL, &attr, args, environ);
    posix_spawnattr_destroy(&attr);
    idelta_log(@"auto relaunch: spawn helper -> %d (pid %d)", err, child);
    return err == 0;
}

static void idelta_helperLog(const char *path, const char *msg, int value)
{
    FILE *f = fopen(path, "a");
    if (f == NULL)
        return;
    fprintf(f, "[relaunch helper] %s %d\n", msg, value);
    fclose(f);
}

// Работает вместо игры в процессе-помощнике; не возвращается
static void idelta_runRelaunchHelper(char **argv) __attribute__((noreturn));
static void idelta_runRelaunchHelper(char **argv)
{
    pid_t parent = (pid_t)atoi(argv[2]);
    const char *log = argv[4];
    for (int i = 0; i < 200 && kill(parent, 0) == 0; i++)  // до 10 секунд ждём, пока игра закроется
        usleep(50000);
    usleep(400000);
    CFStringRef bid = CFStringCreateWithCString(NULL, argv[3], kCFStringEncodingUTF8);
    int result = -1;
    void *sbs = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_NOW);
    int (*launch)(CFStringRef, Boolean) = sbs ? (int (*)(CFStringRef, Boolean))dlsym(sbs, "SBSLaunchApplicationWithIdentifier") : NULL;
    for (int attempt = 0; launch != NULL && attempt < 8; attempt++)
    {
        result = launch(bid, false);
        idelta_helperLog(log, "SBSLaunchApplicationWithIdentifier", result);
        if (result == 0)
            break;
        usleep(400000);
    }
    if (result != 0)
    {
        // запасной способ
        Class ws = NSClassFromString(@"LSApplicationWorkspace");
        id workspace = [ws performSelector:@selector(defaultWorkspace)];
        BOOL ok = NO;
        if ([workspace respondsToSelector:@selector(openApplicationWithBundleID:)])
            ok = ((BOOL (*)(id, SEL, NSString *))objc_msgSend)(workspace, @selector(openApplicationWithBundleID:), (__bridge NSString *)bid);
        idelta_helperLog(log, "openApplicationWithBundleID", ok);
    }
    _exit(0);
}

// ---- Только горизонтально ----
// Иногда экран уходил в вертикаль: окно движка (и лаунчер) разрешают все ориентации. Ответ делегата приложения
// application:supportedInterfaceOrientationsForWindow: система пересекает с ответом окна — даём только альбомную
static NSUInteger idelta_landscapeOnly(id self, SEL _cmd, UIApplication *app, UIWindow *window)
{
    return UIInterfaceOrientationMaskLandscape;
}

static void idelta_lockLandscape(void)
{
    id delegate = [UIApplication sharedApplication].delegate;
    if (delegate == nil)
        return;
    SEL sel = @selector(application:supportedInterfaceOrientationsForWindow:);
    Class cls = [delegate class];
    if (!class_addMethod(cls, sel, (IMP)idelta_landscapeOnly, "Q@:@@"))
        method_setImplementation(class_getInstanceMethod(cls, sel), (IMP)idelta_landscapeOnly);
    // попросить систему перечитать ориентации (iOS 16+), иначе — повернуть сразу
    UIViewController *root = [UIApplication sharedApplication].keyWindow.rootViewController;
    if (@available(iOS 16.0, *))
        [root setNeedsUpdateOfSupportedInterfaceOrientations];
    else
        [UIViewController attemptRotationToDeviceOrientation];
    idelta_log(@"orientation locked to landscape (%@)", NSStringFromClass(cls));
}

// iDelta XP: номер главы из idelta_next.txt -> новая папка для bundlePath, дальше — сброс игры в кадре (idelta_xpFrame)
static void idelta_xpRequestSwitch(NSString *req)
{
    NSString *s = [NSString stringWithContentsOfFile:req encoding:NSUTF8StringEncoding error:nil] ?: @"";
    [[NSFileManager defaultManager] removeItemAtPath:req error:nil];
    int chapter = 0;
    for (NSUInteger i = 0; i < s.length; i++)
    {
        unichar ch = [s characterAtIndex:i];
        if (ch >= '0' && ch <= '9') chapter = chapter * 10 + (ch - '0');
        else if (chapter > 0) break;
    }
    NSString *dir = chapter >= 1 ? [s_xpRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"c%d", chapter]] : s_xpRoot;
    if (![[NSFileManager defaultManager] fileExistsAtPath:[dir stringByAppendingPathComponent:@"games/game.ios"]])
    {
        idelta_log(@"xp: chapter %d data missing at %@", chapter, dir);
        return;
    }
    if (s_origBundlePath == NULL)
    {
        Method m = class_getInstanceMethod([NSBundle class], @selector(bundlePath));
        s_origBundlePath = method_setImplementation(m, (IMP)idelta_bundlePath);
    }
    idelta_holdEngineFrames();   // перехват кадров — там идёт сама смена
    [s_overridePath release];
    s_overridePath = [dir copy];
    s_xpPhase = 1;
    s_xpFrames = 0;
    s_xpLastState = -1;
    idelta_log(@"xp: switch to chapter %d -> %@", chapter, dir);
}

static void idelta_watchForSwitch(void)
{
    NSString *req = idelta_requestFile();
    [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        if (![[NSFileManager defaultManager] fileExistsAtPath:req])
            return;
        if (s_xp)
        {
            if (s_xpPhase != 0)
                return;   // предыдущая смена ещё идёт
            idelta_xpRequestSwitch(req);
            return;
        }
        [timer invalidate];
        idelta_log(@"switch requested: %@ = %@", req, [NSString stringWithContentsOfFile:req encoding:NSUTF8StringEncoding error:nil]);
        // Даём игре дорисовать сообщение о перезапуске
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (idelta_autoRelaunchEnabled())
                idelta_spawnRelauncher();
            exit(0);
        });
    }];
}

// ---- Фон: продолжение загрузки игры и проверка новых версий ----
// iOS будит приложение, когда фоновая сессия загрузки закончила работу (даже если iDelta была выгружена):
// делегат получает application:handleEventsForBackgroundURLSession:… — пересоздаём установщик с той же сессией
static void idelta_resumeInstaller(void (^done)(void))
{
    if (s_installer == nil)
        s_installer = [[IDeltaInstaller alloc] init];
    if (s_installer.files == nil && ![s_installer loadState] && done == nil)
        return;
    if (done) s_installer.backgroundDone = done;
    [s_installer attach];
    idelta_log(@"installer resumed (%lu parts, %lu downloaded, %lu extracted)", (unsigned long)s_installer.files.count,
               (unsigned long)s_installer.downloaded.count, (unsigned long)s_installer.extracted.count);
}

static void idelta_handleBackgroundSession(id self, SEL _cmd, UIApplication *app, NSString *identifier, void (^done)(void))
{
    idelta_log(@"background session events: %@", identifier);
    if ([identifier isEqualToString:kIDeltaDownloadSession])
        idelta_resumeInstaller(done);
    else
        done();
}

// Проверка новой версии в фоне (BGAppRefreshTask): iOS сама решает когда — обычно раз в несколько часов.
// Новая сборка приложения или новые файлы игры -> уведомление (по одному разу на версию)
static NSString *const kIDeltaVersionTask = @"com.idelta.versioncheck";

static int idelta_vnum(NSString *v)
{
    NSString *digits = [[v componentsSeparatedByCharactersInSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]] componentsJoinedByString:@""];
    return digits.intValue;
}

static void idelta_checkVersion(void (^done)(BOOL))
{
    NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:[IDELTA_SERVER stringByAppendingString:@"/version"]]
                                         cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSDictionary *v = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![v isKindOfClass:[NSDictionary class]]) { done(NO); return; }
        NSString *mine = [[NSString stringWithContentsOfFile:[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"idelta_version.txt"] encoding:NSUTF8StringEncoding error:nil]
                          stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSString *app = v[@"builds"][idelta_buildKind()][@"version"];
        NSString *game = v[@"game"];
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        if ([app isKindOfClass:[NSString class]] && idelta_vnum(app) > idelta_vnum(mine) && ![[ud stringForKey:@"idelta_notified_app"] isEqualToString:app])
        {
            [ud setObject:app forKey:@"idelta_notified_app"];
            idelta_notify(@"Доступно обновление iDelta", [NSString stringWithFormat:@"Вышла %@ — откройте iDelta и нажмите «Установить».", app]);
        }
        if (idelta_installId().length)
        {
            // новые ответы в почте приложения
            NSData *md = [NSData dataWithContentsOfURL:[NSURL URLWithString:[NSString stringWithFormat:@"%@/mail/unread?install=%@", IDELTA_SERVER, idelta_installId()]]];
            NSDictionary *mu = md ? [NSJSONSerialization JSONObjectWithData:md options:0 error:nil] : nil;
            NSInteger unread = [mu isKindOfClass:[NSDictionary class]] ? [mu[@"unread"] integerValue] : 0;
            if (unread > [ud integerForKey:@"idelta_notified_mail"])
                idelta_notify(@"✉️ Почта iDelta", unread == 1 ? @"Пришёл ответ — откройте iDelta → «Почта»." : [NSString stringWithFormat:@"Новых ответов: %ld — откройте iDelta → «Почта».", (long)unread]);
            [ud setInteger:unread forKey:@"idelta_notified_mail"];
        }
        if (idelta_gameDownloaded() && [game isKindOfClass:[NSString class]] && idelta_vnum(game) > idelta_vnum(idelta_installedGameVersion())
                 && ![[ud stringForKey:@"idelta_notified_game"] isEqualToString:game])
        {
            [ud setObject:game forKey:@"idelta_notified_game"];
            idelta_notify(@"Обновление игры", [NSString stringWithFormat:@"Файлы игры %@ — в iDelta нажмите «Обновить» у порта.", game]);
        }
        done(YES);
    }] resume];
}

static void idelta_scheduleVersionCheck(void)
{
    if (@available(iOS 13.0, *))
    {
        BGAppRefreshTaskRequest *r = [[[BGAppRefreshTaskRequest alloc] initWithIdentifier:kIDeltaVersionTask] autorelease];
        r.earliestBeginDate = [NSDate dateWithTimeIntervalSinceNow:3 * 60 * 60];
        NSError *e = nil;
        [[BGTaskScheduler sharedScheduler] submitTaskRequest:r error:&e];
        if (e) idelta_log(@"version check schedule: %@", e.localizedDescription);
    }
}

static void idelta_registerBackground(void)
{
    // делегат GameMaker не умеет фоновые сессии — добавляем метод
    Class delegate = NSClassFromString(@"iPad_RunnerAppDelegate");
    if (delegate)
        class_addMethod(delegate, @selector(application:handleEventsForBackgroundURLSession:completionHandler:),
                        (IMP)idelta_handleBackgroundSession, "v@:@@@?");
    if (@available(iOS 13.0, *))
    {
        [[BGTaskScheduler sharedScheduler] registerForTaskWithIdentifier:kIDeltaVersionTask usingQueue:nil launchHandler:^(BGTask *task) {
            idelta_scheduleVersionCheck();   // следующая проверка
            task.expirationHandler = ^{ [task setTaskCompletedWithSuccess:NO]; };
            idelta_checkVersion(^(BOOL ok) { [task setTaskCompletedWithSuccess:ok]; });
        }];
    }
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
                                                  usingBlock:^(NSNotification *n) { idelta_scheduleVersionCheck(); }];
}

__attribute__((constructor)) static void idelta_init(void)
{
    // Процесс-помощник авто-перезапуска: игру не запускаем
    if (*_NSGetArgc() >= 5 && strcmp((*_NSGetArgv())[1], "--idelta-relaunch") == 0)
        idelta_runRelaunchHelper(*_NSGetArgv());

    @autoreleasepool
    {
        // Базовый адрес нашего бинарника (движок слинкован в него же). _dyld_get_image_header(0)
        // для этого не годится: на iOS 16 (dyld4) нулевой образ — не основной исполняемый файл
        Dl_info self_info;
        if (dladdr((const void *)&minimalfunction, &self_info))
            s_mainHeader = (const struct mach_header *)self_info.dli_fbase;
        s_mainBundle = [NSBundle mainBundle];
        NSString *bundle = [s_mainBundle bundlePath];

        NSString *req = idelta_requestFile();
        idelta_log(@"---- start, bundle=%@ docs=%@", bundle, idelta_documents());
        idelta_log(@"documents: %@", [[NSFileManager defaultManager] contentsOfDirectoryAtPath:idelta_documents() error:nil]);
        NSData *raw = [NSData dataWithContentsOfFile:req];
        [[NSFileManager defaultManager] removeItemAtPath:req error:nil];
        // Берём первые цифры из файла, что бы вокруг ни было (BOM, перевод строки и т.п.)
        int chapter = 0;
        if (raw != nil)
        {
            const unsigned char *b = (const unsigned char *)raw.bytes;
            for (NSUInteger i = 0; i < raw.length; i++)
            {
                if (b[i] >= '0' && b[i] <= '9')
                    chapter = chapter * 10 + (b[i] - '0');
                else if (chapter > 0)
                    break;
            }
        }
        idelta_log(@"request file %@: %@ (%lu bytes) -> chapter %d", req, raw ? @"found" : @"absent",
                   (unsigned long)raw.length, chapter);

        // Где лежит игра: внутри приложения (личная сборка) или скачанная в Documents/iDelta_game (публичная)
        BOOL bundled = [[NSFileManager defaultManager] fileExistsAtPath:[bundle stringByAppendingPathComponent:@"games/game.ios"]];
        BOOL downloaded = idelta_gameDownloaded();
        NSString *root = bundled ? bundle : idelta_gameRoot();
        s_gameInstalled = bundled || downloaded;
        s_xp = [[NSFileManager defaultManager] fileExistsAtPath:[bundle stringByAppendingPathComponent:@"idelta_xp.txt"]];
        s_xpRoot = [root copy];
        // включённая «версия игры» — её дерево (ссылки на оригинал + свои файлы)
        NSString *variantRoot = s_gameInstalled ? idelta_variantRootOrNil() : nil;
        if (variantRoot)
        {
            root = variantRoot;
            idelta_log(@"game version in use: %@", idelta_activeVariant());
        }
        if (s_xp)
            idelta_log(@"iDelta XP: in-app chapter switching is on");
        idelta_log(@"game: bundled=%d downloaded=%d", bundled, downloaded);

        if (chapter >= 1 || !bundled || variantRoot)
        {
            NSString *dir = chapter >= 1 ? [root stringByAppendingPathComponent:[NSString stringWithFormat:@"c%d", chapter]] : root;
            NSString *data = [dir stringByAppendingPathComponent:@"games/game.ios"];
            BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:data];
            idelta_log(@"game data %@ exists=%d", data, exists);
            // Подмена ставится всегда, когда игра не в самом приложении: путь можно задать и позже,
            // сразу после установки (idelta_useDownloadedGame)
            if (exists)
                s_overridePath = [dir copy];
            if (exists || !bundled)
            {
                Method m = class_getInstanceMethod([NSBundle class], @selector(bundlePath));
                s_origBundlePath = method_setImplementation(m, (IMP)idelta_bundlePath);
                idelta_log(@"bundlePath override installed: %@ (orig IMP %p)", s_overridePath, s_origBundlePath);
            }
        }

        // Лимит открытых файлов: по умолчанию ~256, а русификатор держит открытыми потоками все свои звуки
        // (в главе 5 их почти сотня) — к бою файлы музыки уже не открывались. Поднимаем до допустимого максимума
        struct rlimit rl;
        if (getrlimit(RLIMIT_NOFILE, &rl) == 0)
        {
            rlim_t before = rl.rlim_cur;
            rl.rlim_cur = (rl.rlim_max == RLIM_INFINITY || rl.rlim_max > 10240) ? 10240 : rl.rlim_max;
            int ok = setrlimit(RLIMIT_NOFILE, &rl);
            struct rlimit now;
            getrlimit(RLIMIT_NOFILE, &now);
            idelta_log(@"open files limit: %llu -> %llu (setrlimit %d)", (unsigned long long)before, (unsigned long long)now.rlim_cur, ok);
        }

        BOOL needMic = (chapter == 4 && s_overridePath != nil);
        // лаунчер — при обычном запуске (не при переходе между главами и не при возврате в меню) и всегда,
        // если игра ещё не установлена. Пока он открыт, движок не рисует кадры — игра даже не начинает грузиться
        BOOL showLauncher = (raw == nil) || !s_gameInstalled;
        if (showLauncher)
            idelta_holdEngineFrames();
        idelta_registerBackground();
        dispatch_async(dispatch_get_main_queue(), ^{
            idelta_lockLandscape();
            idelta_resumeInstaller(nil);   // незаконченная установка (iOS могла докачать части, пока приложение было закрыто)
            idelta_askNotifications();
            idelta_ping();   // статистика установок (/stats в боте)
            idelta_watchAutoBackup();   // авто-бэкап сохранений в облако
            idelta_watchForSwitch();
            idelta_watchAudioRoute();
            idelta_watchMultitouch();
            idelta_watchKeyboardAndMouse();
            idelta_watchNativeButtons();
            idelta_watchExtras();
            if (showLauncher)
                idelta_showLauncher();
            // Чуть позже старта движка, чтобы его настройка звука не перебила нашу
            if (needMic)
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    idelta_enableMicrophone();
                });
        });
    }
}
