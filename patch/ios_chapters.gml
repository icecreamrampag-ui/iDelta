// Переход между главами на iOS. game_change() там ничего не делает, поэтому:
// пишем номер главы в idelta_next.txt (папка Documents = область сохранений GameMaker),
// нативный код приложения (arch.mm) закрывает игру, а при следующем запуске открывает нужную главу.
// Параметры запуска, которые на ПК передаются через командную строку, кладём в idelta_params.txt.

function ios_log(line)
{
    var f = file_text_open_append("ios_chapter_log.txt");
    if (f < 0)
        return;
    file_text_write_string(f, string(current_hour) + ":" + string(current_minute) + ":" + string(current_second) + " " + line);
    file_text_writeln(f);
    file_text_close(f);
}

// Любая необработанная ошибка GML пишется в лог целиком, со стеком вызовов
function ios_install_error_log()
{
    if (os_type != os_ios)
        return;
    exception_unhandled_handler(function(ex)
    {
        ios_log("UNHANDLED: " + string(ex.longMessage));
        ios_log("STACK: " + string(ex.stacktrace));
        return 0;
    });
}

// Общие для меню и глав папки (mus/, lang/). На ПК это working_directory + "../"; на iPhone глава лежит в
// DELTARUNE.app/cN/games/, а общие файлы — в DELTARUNE.app/games/, поэтому строим абсолютный путь без «..»
function ios_shared_dir(sub)
{
    if (os_type != os_ios)
        return working_directory + "../" + sub;
    // В папке главы лежит симлинк shared -> ../../games (кладёт pack_ipa.py): путь остаётся внутри
    // рабочей папки главы, куда GameMaker точно пускает файловые функции
    // directory_exists для папок внутри приложения на iOS может отвечать «нет», поэтому проверяем ссылку по файлу,
    // который точно лежит в общей папке (options.ini меню). Иначе для mus/ уходили в абсолютный путь — музыки не было
    var via_link = working_directory + "shared/" + sub;
    if (file_exists(working_directory + "shared/options.ini") || directory_exists(via_link) || file_exists(via_link + "settings.json"))
        return via_link;
    var wd = working_directory;
    // отрезаем два последних сегмента: ".../cN/games/" -> ".../"
    var cut = 0;
    var slashes = 0;
    for (var i = string_length(wd) - 1; i >= 1; i--)
    {
        if (string_char_at(wd, i) == "/")
        {
            slashes++;
            if (slashes == 2)
            {
                cut = i;
                break;
            }
        }
    }
    if (cut == 0)
        return working_directory + "../" + sub;
    return string_copy(wd, 1, cut) + "games/" + sub;
}

// Язык игры и порта. Русификатор (DeltranslatePatch) включается, только если в папке перевода есть
// settings.json, иначе игра идёт на оригинальном английском. Выбор в «Настройках порта» лежит в
// idelta_lang.txt: "auto" (по умолчанию) — русский для языка устройства ru/uk/be, иначе английский; "ru"; "en".
// Читаем один раз за запуск: перевод и шрифты игра загружает при старте
function ios_lang_choice()
{
    if (!file_exists("idelta_lang.txt"))
        return "auto";
    var f = file_text_open_read("idelta_lang.txt");
    if (f < 0)
        return "auto";
    var c = string_lower(string_letters(file_text_read_string(f)));
    file_text_close(f);
    return (c == "ru" || c == "en") ? c : "auto";
}

function ios_lang_device_ru()
{
    var l = string_lower(string_copy(os_get_language(), 1, 2));
    return l == "ru" || l == "uk" || l == "be";
}

function ios_lang_is_ru()
{
    if (!variable_global_exists("idelta_lang_ru"))
    {
        var c = ios_lang_choice();
        global.idelta_lang_ru = (c == "ru") || (c == "auto" && ios_lang_device_ru());
    }
    return global.idelta_lang_ru;
}

// Установлен ли русский перевод (папка lang/ с settings.json рядом с меню). Проверяем один раз за запуск
function ios_lang_ru_installed()
{
    if (!variable_global_exists("idelta_ru_installed"))
        global.idelta_ru_installed = file_exists(working_directory + "lang/settings.json")
            || file_exists(ios_shared_dir("lang/") + "settings.json");
    return global.idelta_ru_installed;
}

// Папка перевода для игры. Для английского — соседняя lang_en/ (кладёт сборка): без settings.json, поэтому
// русификатор не включается; там только оригинальные английские строки (chapter1/strings.json из lang_en.json
// главы 1) и пустые strings.json — без них DeltranslatePatch падает
function ios_lang_dir(base)
{
    // русский — только если перевод действительно установлен (в публичной версии его нет по умолчанию)
    if (ios_lang_is_ru() && file_exists(base + "settings.json"))
        return base;
    return string_copy(base, 1, string_length(base) - string_length("lang/")) + "lang_en/";
}

// Вернуться в лаунчер iDelta: нативная часть (arch.mm) видит файл и показывает лаунчер поверх меню
function ios_to_launcher()
{
    ios_log("quit -> launcher");
    // звук глушим сразу, не дожидаясь, пока лаунчер появится (вернёт громкость touch_extras.gml после «Играть»)
    tcx_init();
    if (!global.tcx_bg)
    {
        global.tcx_bg = true;
        global.tcx_bg_gain = audio_get_master_gain(0);
        audio_master_gain(0);
    }
    global.tcx_launcher_wait = 60;
    ios_write_file("idelta_launcher.txt", "1");
}

// «Выйти» в главе (выбор сохранений и т.п.): game_end на iOS закрыл бы игру — вместо этого лаунчер iDelta.
// Все вызовы game_end в главах ведут сюда (ios_patch.csx, кроме этого файла). Комнату перезапускаем:
// после «Играть» — снова свежий экран главы
function ios_game_end()
{
    if (os_type != os_ios)
    {
        game_end();
        return;
    }
    ios_to_launcher();
    room_restart();
}

// Путь к общей папке для потокового звука (музыка): относительный "shared/mus/" через ссылку в папке главы —
// так же, как меню открывает "mus/...". На ПК — как раньше
function ios_shared_stream_dir(sub)
{
    if (os_type != os_ios)
        return working_directory + "../" + sub;
    return "shared/" + sub;
}

function ios_write_file(name, text)
{
    var f = file_text_open_write(name);
    if (f < 0)
        return false;
    file_text_write_string(f, text);
    file_text_close(f);
    return true;
}

// chapter = 0 — меню выбора глав
function ios_change_game(chapter, params)
{
    ios_log("switch to " + string(chapter) + " params=" + string(params) + " wd=" + working_directory);
    ios_write_file("idelta_params.txt", string(params));
    ios_write_file("idelta_next.txt", string(chapter));
    global.ios_switching = true;
}

// Параметры запуска на iOS: читаются один раз из idelta_params.txt и сразу удаляются,
// чтобы следующий обычный запуск приложения не получил старые параметры
function ios_load_params()
{
    if (variable_global_exists("ios_params"))
        return;
    global.ios_params = [];
    if (!file_exists("idelta_params.txt"))
        return;
    var f = file_text_open_read("idelta_params.txt");
    var text = "";
    while (!file_text_eof(f))
    {
        text += file_text_read_string(f);
        file_text_readln(f);
    }
    file_text_close(f);
    file_delete("idelta_params.txt");
    // Делим по пробелам вручную: string_split/string_trim появились позже LTS 2022
    var token = "";
    for (var i = 1; i <= string_length(text) + 1; i++)
    {
        var ch = (i <= string_length(text)) ? string_char_at(text, i) : " ";
        if (ch == " " || ch == chr(9) || ch == chr(10) || ch == chr(13))
        {
            if (token != "")
                global.ios_params[array_length(global.ios_params)] = token;
            token = "";
        }
        else
            token += ch;
    }
    ios_log("params loaded: [" + text + "] count=" + string(array_length(global.ios_params)) + " wd=" + working_directory);
}

function ios_parameter_count()
{
    if (os_type != os_ios)
        return parameter_count();
    ios_load_params();
    return array_length(global.ios_params);
}

function ios_parameter_string(n)
{
    if (os_type != os_ios)
        return parameter_string(n);
    ios_load_params();
    if (n == 0)
        return "iDelta";
    if (n >= 1 && n <= array_length(global.ios_params))
        return global.ios_params[n - 1];
    return "";
}
