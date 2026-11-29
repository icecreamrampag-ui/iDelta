// Патч Deltarune под iOS: сенсорное управление, переключение глав, заглушки Windows-расширений.
// Переменные окружения:
//   PATCH_DIR  - папка с touch_*.gml
//   PATCH_KIND - launcher | chapter
using System.IO;
using System.Linq;

EnsureDataLoaded();

var dir = Environment.GetEnvironmentVariable("PATCH_DIR");
var kind = Environment.GetEnvironmentVariable("PATCH_KIND");
var gctx = new GlobalDecompileContext(Data);
var settings = Data.ToolInfo.DecompilerSettings;

string Decompile(string name)
{
    var code = Data.Code.ByName(name);
    if (code == null) throw new Exception("Нет code entry " + name);
    return new Underanalyzer.Decompiler.DecompileContext(gctx, code, settings).DecompileToString();
}

// Вставляет текст перед n-м (с нуля) вхождением якоря, проверяя, что вхождений ровно expected
string InsertBefore(string text, string anchor, int expected, Func<int, string> insert)
{
    var parts = text.Split(new[] { anchor }, StringSplitOptions.None);
    if (parts.Length - 1 != expected)
        throw new Exception("Ожидалось " + expected + " вхождений '" + anchor + "', найдено " + (parts.Length - 1));
    var sb = new System.Text.StringBuilder(parts[0]);
    for (int i = 1; i < parts.Length; i++)
        sb.Append(insert(i - 1)).Append(anchor).Append(parts[i]);
    return sb.ToString();
}

if (Data.Code.ByName("gml_GlobalScript_scr_touchctl") != null)
    throw new Exception("Файл уже пропатчен (есть scr_touchctl)");

UndertaleModLib.Compiler.CodeImportGroup group = new(Data, gctx, settings);


// Тестовая сборка для ПК: без звука и в окне
var testStep = "";
if (Environment.GetEnvironmentVariable("PATCH_TEST") == "1")
    testStep = "\naudio_master_gain(0);\nif (window_get_fullscreen())\n    window_set_fullscreen(false);\n";

// 1. Управление живёт в obj_gamecontroller: он постоянный, есть в меню и во всех главах,
// и меню выбора глав не выключает его, когда деактивирует остальные объекты
group.QueueReplace("gml_GlobalScript_scr_touchctl",
    "function touchctl_init()\n{\n" + File.ReadAllText(Path.Combine(dir, "touch_create.gml")) + "\n}\n\n" +
    "function touchctl_step()\n{\n" +
    "if (!variable_instance_exists(id, \"tc_keys\"))\n    touchctl_init();\n" +
    File.ReadAllText(Path.Combine(dir, "touch_beginstep.gml")) + testStep + "\n}\n\n" +
    "function touchctl_draw()\n{\n" +
    "if (!variable_instance_exists(id, \"tc_keys\"))\n    return;\n" +
    File.ReadAllText(Path.Combine(dir, "touch_drawgui.gml")) + "\n}\n\n" +
    File.ReadAllText(Path.Combine(dir, "touch_keys.gml")) + "\n\n" +
    File.ReadAllText(Path.Combine(dir, "touch_mouse.gml")) + "\n\n" +
    File.ReadAllText(Path.Combine(dir, "touch_mic.gml")) + "\n\n" +
    File.ReadAllText(Path.Combine(dir, "touch_layout.gml")) + "\n\n" +
    File.ReadAllText(Path.Combine(dir, "touch_extras.gml")) + "\n\n" +
    File.ReadAllText(Path.Combine(dir, "touch_style.gml")) + "\n\n" +
    File.ReadAllText(Path.Combine(dir, "touch_debug.gml")));

// Begin Step уже есть: вызов ставим в начало, потому что дальше в событии могут быть exit
group.QueueReplace("gml_Object_obj_gamecontroller_Step_1",
    "touchctl_step();\n" + Decompile("gml_Object_obj_gamecontroller_Step_1"));

// Отметка в логе, что глава реально запустилась (для диагностики перехода между главами)
if (kind != "launcher")
    group.QueueReplace("gml_Object_obj_gamecontroller_Create_0",
        "if (os_type == os_ios && instance_number(obj_gamecontroller) <= 1)\n{\n    ios_install_error_log();\n    ios_log(\"chapter data started wd=\" + working_directory + \" shared lang=\" + ios_shared_dir(\"lang/\") + \" settings=\" + string(file_exists(ios_shared_dir(\"lang/\") + \"settings.json\")) + \" mus=\" + ios_shared_stream_dir(\"mus/\") + \" mus_ok=\" + string(file_exists(ios_shared_stream_dir(\"mus/\") + \"acid_tunnel.ogg\")) + \" gain=\" + string(audio_get_master_gain(0)));\n}\n"
        + Decompile("gml_Object_obj_gamecontroller_Create_0"));
// Draw GUI End у контроллера нет: рисуем после всего остального интерфейса
if (Data.Code.ByName("gml_Object_obj_gamecontroller_Draw_75") != null)
    throw new Exception("У obj_gamecontroller уже есть Draw GUI End");
group.QueueReplace("gml_Object_obj_gamecontroller_Draw_75", "touchctl_draw();\n");

// 2. Переключение глав на iOS (см. ios_chapters.gml): папки chapterN_ios рядом с game.ios меню,
// путь к данным главы — в параметре -game, как у PS4/PS5 в самой игре
group.QueueReplace("gml_GlobalScript_scr_ios_chapters", File.ReadAllText(Path.Combine(dir, "ios_chapters.gml")));
if (kind == "launcher")
{
    group.QueueAppend("gml_Object_obj_CHAPTER_SELECT_Create_0", @"
global.idelta_credits = true;
if (os_type == os_ios)
{
    ios_install_error_log();
    ios_log(""launcher started wd="" + working_directory);
    launch_game = function(arg0)
    {
        audio_stop_all();
        ios_change_game(_target_chapter, get_chapter_switch_parameters());
    };
    // «Выйти» — не закрывать игру, а вернуться в лаунчер iDelta (arch.mm). Меню при выходе отключает своё
    // управление и ждёт закрытия игры, поэтому перезапускаем комнату: после «Играть» — свежий выбор глав
    quit = function()
    {
        ios_to_launcher();
        room_restart();
    };
}
");
}
else
{
    var sw = Decompile("gml_GlobalScript_scr_chapterswitch");
    sw = InsertBefore(sw, "case os_macosx:", 2, i => i == 0
        ? "case os_ios:\n                    ios_change_game(0, parameters);\n                    break;\n                "
        : "case os_ios:\n                    ios_change_game(arg0, parameters);\n                    break;\n                ");
    group.QueueReplace("gml_GlobalScript_scr_chapterswitch", sw);

    // 3. shader_replace_simple работает только через Direct3D 11 (Windows)
    if (Data.Code.ByName("gml_GlobalScript_shader_replace_simple_macros") != null)
    {
        group.QueueReplace("gml_GlobalScript_shader_replace_simple_macros", @"
function shader_replace_simple_reset_hook()
{
    shader_reset();
    if (os_type == os_windows)
        shader_replace_simple_sync(-1);
}

function shader_replace_simple_set_hook()
{
    shader_set(argument0);
    if (os_type == os_windows)
        shader_replace_simple_sync(argument0);
}

function shader_replace_simple_macros()
{
}
");
        group.QueueReplace("gml_Script_shader_replace_simple",
            "if (os_type != os_windows)\n    return 0;\n" + Decompile("gml_Script_shader_replace_simple"));
    }
}

// 5. Встроенные шрифты -> TTF (см. fonts_hook.gml); нужно только для публичного движка 2023.x,
// на LTS 2022.0.3 встроенные шрифты работают. Включается PATCH_FONTHOOK=1
bool fontHook = Environment.GetEnvironmentVariable("PATCH_FONTHOOK") == "1";
if (fontHook)
    group.QueueReplace("gml_GlobalScript_scr_tc_fonts",
        File.ReadAllText(Path.Combine(dir, "fonts_hook.gml")).Replace("TC_BUILTIN_FONTS", Data.Fonts.Count.ToString()));

group.Import();

if (fontHook)
{
var setFont = Data.Functions.ByName("draw_set_font");
var tcSetFont = Data.Functions.ByName("gml_Script_tc_draw_set_font") ?? Data.Functions.ByName("tc_draw_set_font");
if (setFont == null || tcSetFont == null)
    throw new Exception("Не нашёл draw_set_font или tc_draw_set_font в FUNC");
int fontCalls = 0;
foreach (var code in Data.Code)
{
    if (code == null || code.Name.Content.Contains("scr_tc_fonts")) continue;
    foreach (var inst in code.Instructions)
    {
        if (inst.ValueFunction == setFont)
        {
            inst.ValueFunction = tcSetFont;
            fontCalls++;
        }
    }
}
Console.WriteLine("FONT_CALLS_REDIRECTED " + fontCalls + " via " + tcSetFont.Name.Content);
}

// 8. Все проверки клавиш в игре -> tc_keyboard_check* (клавиатура ИЛИ сенсорные кнопки), кроме самих обёрток
{
    var keyRedirects = new Dictionary<string, string>
    {
        ["keyboard_check"] = "tc_keyboard_check",
        ["keyboard_check_pressed"] = "tc_keyboard_check_pressed",
        ["keyboard_check_released"] = "tc_keyboard_check_released",
        // запись с микрофона — чтобы показывать кнопку настроек микрофона (touch_mic.gml)
        ["audio_start_recording"] = "tc_audio_start_recording",
        ["audio_stop_recording"] = "tc_audio_stop_recording",
        // потоковый звук: на iOS — по пути относительно папки игры (touch_keys.gml)
        ["audio_create_stream"] = "tc_audio_create_stream",
        // запуски звука — для режима отладки (touch_debug.gml); без отладки просто передаются дальше
        ["audio_play_sound"] = "tc_audio_play_sound",
        // геймпад можно выключить в меню шестерёнки (touch_keys.gml)
        ["gamepad_is_connected"] = "tc_gamepad_is_connected",
        ["gamepad_button_check"] = "tc_gamepad_button_check",
        ["gamepad_button_check_pressed"] = "tc_gamepad_button_check_pressed",
        ["gamepad_button_check_released"] = "tc_gamepad_button_check_released",
        ["gamepad_button_value"] = "tc_gamepad_button_value",
        ["gamepad_axis_value"] = "tc_gamepad_axis_value",
    };
    var keyMap = new Dictionary<UndertaleFunction, UndertaleFunction>();
    foreach (var pair in keyRedirects)
    {
        var from = Data.Functions.ByName(pair.Key);
        if (from == null) continue;  // игра эту проверку не использует
        var to = Data.Functions.ByName("gml_Script_" + pair.Value) ?? Data.Functions.ByName(pair.Value);
        if (to == null) throw new Exception("Не нашёл " + pair.Value);
        keyMap[from] = to;
    }
    int keyCalls = 0;
    foreach (var code in Data.Code)
    {
        if (code == null || code.Name.Content.Contains("scr_touchctl")) continue;
        foreach (var inst in code.Instructions)
        {
            if (inst.ValueFunction != null && keyMap.TryGetValue(inst.ValueFunction, out var target))
            {
                inst.ValueFunction = target;
                keyCalls++;
            }
        }
    }
    Console.WriteLine("KEY_CALLS_REDIRECTED " + keyCalls);
}

// 9. Мышь (бой с Майком в главе 4 и т.п.): все чтения мыши -> tc_mouse_* (курсор-тачпад из touch_mouse.gml).
// Внутренние инструменты разработчиков (редакторы, отладка) не трогаем
{
    var mouseGroup = new UndertaleModLib.Compiler.CodeImportGroup(Data, gctx, settings);
    var mouseRules = new List<(System.Text.RegularExpressions.Regex, string)>
    {
        (new System.Text.RegularExpressions.Regex(@"(?<![\w.])device_mouse_check_button\(\s*0\s*,"), "tc_mouse_check_button("),
        (new System.Text.RegularExpressions.Regex(@"(?<![\w.])mouse_check_button_pressed\("), "tc_mouse_check_button_pressed("),
        (new System.Text.RegularExpressions.Regex(@"(?<![\w.])mouse_check_button_released\("), "tc_mouse_check_button_released("),
        (new System.Text.RegularExpressions.Regex(@"(?<![\w.])mouse_check_button\("), "tc_mouse_check_button("),
        (new System.Text.RegularExpressions.Regex(@"(?<![\w.])mouse_x(?!\w)"), "tc_mouse_x()"),
        (new System.Text.RegularExpressions.Regex(@"(?<![\w.])mouse_y(?!\w)"), "tc_mouse_y()"),
    };
    var skip = new[] { "scr_touchctl", "scr_ios_chapters", "_old", "rhythmgame_editor", "cutscene_maker", "battletester", "debug", "obj_time_Step_1" };
    int mouseEdits = 0;
    foreach (var code in Data.Code.ToList())
    {
        if (code == null || code.ParentEntry != null) continue;
        if (skip.Any(s => code.Name.Content.Contains(s))) continue;
        string text;
        try { text = new Underanalyzer.Decompiler.DecompileContext(gctx, code, settings).DecompileToString(); }
        catch { continue; }
        if (!text.Contains("mouse_")) continue;
        string changed = text;
        foreach (var rule in mouseRules)
            changed = rule.Item1.Replace(changed, rule.Item2);
        if (changed != text)
        {
            mouseGroup.QueueReplace(code.Name.Content, changed);
            mouseEdits++;
            Console.WriteLine("MOUSE_EDIT " + code.Name.Content);
        }
    }
    mouseGroup.Import();
    Console.WriteLine("MOUSE_EDITS " + mouseEdits);
}

// 6. Параметры запуска (launcher, returning_N и т.п.): на iOS их нет в командной строке,
// поэтому в scr_init_launch_parameters читаем их из файла (ios_parameter_* в ios_chapters.gml)
var launchParams = Data.Code.ByName("gml_GlobalScript_scr_init_launch_parameters");
if (launchParams != null)
{
    var redirects = new Dictionary<string, string>
    {
        ["parameter_count"] = "ios_parameter_count",
        ["parameter_string"] = "ios_parameter_string",
    };
    int paramCalls = 0;
    foreach (var pair in redirects)
    {
        var from = Data.Functions.ByName(pair.Key);
        var to = Data.Functions.ByName("gml_Script_" + pair.Value) ?? Data.Functions.ByName(pair.Value);
        if (from == null || to == null)
            throw new Exception("Не нашёл " + pair.Key + " или " + pair.Value);
        foreach (var inst in launchParams.Instructions)
        {
            if (inst.ValueFunction == from)
            {
                inst.ValueFunction = to;
                paramCalls++;
            }
        }
    }
    Console.WriteLine("PARAM_CALLS_REDIRECTED " + paramCalls);
}

// 6b. «Выйти» в главе: game_end -> ios_game_end (лаунчер iDelta вместо закрытия игры). Подменяем вызов прямо
// в байт-коде во всех скриптах и объектах главы, кроме scr_ios_chapters (там сам ios_game_end зовёт game_end на ПК)
if (kind == "chapter")
{
    var endFrom = Data.Functions.ByName("game_end");
    var endTo = Data.Functions.ByName("gml_Script_ios_game_end") ?? Data.Functions.ByName("ios_game_end");
    if (endFrom == null || endTo == null)
        throw new Exception("Не нашёл game_end или ios_game_end");
    int endCalls = 0;
    foreach (var code in Data.Code)
    {
        if (code.ParentEntry != null || code.Name.Content == "gml_GlobalScript_scr_ios_chapters")
            continue;
        foreach (var inst in code.Instructions)
            if (inst.ValueFunction == endFrom)
            {
                inst.ValueFunction = endTo;
                endCalls++;
            }
    }
    Console.WriteLine("GAME_END_REDIRECTED " + endCalls);
}

// 7. На iPhone глава лежит в DELTARUNE.app/cN/games/, а общие музыка и переводы — в DELTARUNE.app/games/.
// working_directory + "../mus/" и "../lang/" заменяем на ios_shared_dir(): на ПК он даёт тот же путь,
// на iOS — абсолютный путь без «..»
if (kind == "chapter")
{
    var pathGroup = new UndertaleModLib.Compiler.CodeImportGroup(Data, gctx, settings);
    var patterns = new Dictionary<string, string>
    {
        // музыка — потоком (audio_create_stream): на iOS он открывается по короткому пути, как "mus/..." в меню,
        // а по абсолютному пути внутри приложения молчит
        ["working_directory + \"../mus/\""] = "ios_shared_stream_dir(\"mus/\")",
        // английский язык (ios_lang_dir в ios_chapters.gml) — папка перевода не находится, русификатор выключен
        ["global.lang_folder = working_directory + \"../lang/\""] = "global.lang_folder = ios_lang_dir(ios_shared_dir(\"lang/\"))",
        ["working_directory + \"../lang/\""] = "ios_shared_dir(\"lang/\")",
        // На iPhone главы всегда запускаются из меню выбора глав. Без этого признака глава ищет музыку в своей
        // папке (а она общая — mus/ меню) и молчит, если файл параметров уже прочитан/удалён
        ["global.launcher = launch_data.is_launcher;"] = "global.launcher = launch_data.is_launcher || os_type == os_ios;",
    };
    int pathEdits = 0;
    foreach (var code in Data.Code.ToList())
    {
        if (code == null || code.ParentEntry != null) continue;
        if (code.Name.Content.Contains("_old") || code.Name.Content.Contains("scr_ios_chapters")) continue;
        string text;
        try { text = new Underanalyzer.Decompiler.DecompileContext(gctx, code, settings).DecompileToString(); }
        catch { continue; }
        string changed = text;
        foreach (var pair in patterns)
            changed = changed.Replace(pair.Key, pair.Value);
        if (changed != text)
        {
            pathGroup.QueueReplace(code.Name.Content, changed);
            pathEdits++;
            Console.WriteLine("PATH_EDIT " + code.Name.Content);
        }
    }
    pathGroup.Import();
    Console.WriteLine("PATH_EDITS " + pathEdits);
}

// 7б. Меню выбора глав: та же папка перевода, но рядом с game.ios меню (working_directory + "lang/")
if (kind == "launcher")
{
    var langGroup = new UndertaleModLib.Compiler.CodeImportGroup(Data, gctx, settings);
    var gcName = "gml_Object_obj_gamecontroller_Create_0";
    var gcText = Decompile(gcName);
    var gcFrom = "global.lang_folder = working_directory + \"lang/\";";
    if (!gcText.Contains(gcFrom)) throw new Exception("Не нашёл выбор папки перевода в " + gcName);
    langGroup.QueueReplace(gcName, gcText.Replace(gcFrom, "global.lang_folder = ios_lang_dir(working_directory + \"lang/\");"));
    langGroup.Import();
    Console.WriteLine("LANG_FOLDER_EDIT launcher");
}

// 4. window_enable_borderless_fullscreen нет в публичных 2023.x; на LTS, возможно, есть.
// Если PATCH_BORDERLESS=1 — перенаправляем её вызовы на show_debug_message (тот же один аргумент)
var borderless = Data.Functions.ByName("window_enable_borderless_fullscreen");
if (borderless != null && Environment.GetEnvironmentVariable("PATCH_BORDERLESS") == "1")
{
    var stub = Data.Functions.ByName("show_debug_message");
    if (stub == null)
    {
        var str = Data.Strings.MakeString("show_debug_message", out int strId);
        stub = new UndertaleFunction { Name = str, NameStringID = strId };
        Data.Functions.Add(stub);
    }
    int redirected = 0;
    foreach (var code in Data.Code)
    {
        if (code == null) continue;
        foreach (var inst in code.Instructions)
        {
            if (inst.ValueFunction == borderless)
            {
                inst.ValueFunction = stub;
                redirected++;
            }
        }
    }
    Data.Functions.Remove(borderless);
    Console.WriteLine("BORDERLESS_REDIRECTED " + redirected);
}

Console.WriteLine("PATCH_OK " + kind + " controller_visible=" + Data.GameObjects.ByName("obj_gamecontroller").Visible);
