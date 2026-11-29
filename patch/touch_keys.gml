// Проверки клавиш игры: настоящая клавиатура ИЛИ сенсорная кнопка с тем же кодом клавиши.
// mode: 0 — зажата, 1 — нажата в этом кадре, 2 — отпущена в этом кадре
function tc_touch_key(key, mode)
{
    if (!variable_global_exists("tc_keys"))
        return false;
    var states = (mode == 0) ? global.tc_down : ((mode == 1) ? global.tc_pressed : global.tc_released);
    for (var i = 0; i < array_length(global.tc_keys); i++)
    {
        if (global.tc_keys[i] == key && states[i])
            return true;
    }
    return tcx_key_state(key, mode);  // доп. кнопки F1 / Esc / Enter (touch_extras.gml)
}

function tc_keyboard_check(key)
{
    return keyboard_check(key) || tc_touch_key(key, 0);
}

function tc_keyboard_check_pressed(key)
{
    return keyboard_check_pressed(key) || tc_touch_key(key, 1);
}

function tc_keyboard_check_released(key)
{
    return keyboard_check_released(key) || tc_touch_key(key, 2);
}

// Потоковый звук (музыка, переведённые песни русификатора). На iOS поток по абсолютному пути внутри приложения
// молчит, а по пути относительно папки игры ("mus/...", "shared/mus/...") играет — отрезаем начало пути.
// Сюда перенаправлены все вызовы audio_create_stream (ios_patch.csx, шаг 8)
function tc_audio_create_stream(path)
{
    if (os_type != os_ios)
        return audio_create_stream(path);
    // путь относительно папки игры: "shared/mus/..." (так заставка и меню сохранений играют)
    var p = path;
    if (string_pos(working_directory, p) == 1)
        p = string_delete(p, 1, string_length(working_directory));
    var s = audio_create_stream(p);
    tcdbg_stream(p, s);
    // диагностика музыки: первые 40 потоков — что открываем, есть ли файл, что вернул движок
    if (!variable_global_exists("tc_stream_count"))
        global.tc_stream_count = 0;
    // первые 40 потоков и все мелодии из mus/ (до 80 записей)
    if (global.tc_stream_count < 40 || (string_pos("mus/", p) > 0 && global.tc_stream_count < 80))
    {
        global.tc_stream_count++;
        var musvol = (variable_global_exists("flag") && is_array(global.flag) && array_length(global.flag) > 16) ? string(global.flag[16]) : "?";
        ios_log("stream " + string(global.tc_stream_count) + ": " + p + " exists=" + string(file_exists(p)) + " id=" + string(s) + " room=" + room_get_name(room) + " music_volume(flag16)=" + musvol);
    }
    return s;
}

// Геймпад: игра (у Deltarune своя поддержка контроллеров) видит его, только если он включён в меню шестерёнки
function tc_gamepad_on()
{
    tcl_init();
    return global.tcl_gamepad;
}

function tc_gamepad_is_connected(dev)
{
    return tc_gamepad_on() && gamepad_is_connected(dev);
}

function tc_gamepad_button_check(dev, button)
{
    return tc_gamepad_on() && gamepad_button_check(dev, button);
}

function tc_gamepad_button_check_pressed(dev, button)
{
    return tc_gamepad_on() && gamepad_button_check_pressed(dev, button);
}

function tc_gamepad_button_check_released(dev, button)
{
    return tc_gamepad_on() && gamepad_button_check_released(dev, button);
}

function tc_gamepad_button_value(dev, button)
{
    return tc_gamepad_on() ? gamepad_button_value(dev, button) : 0;
}

function tc_gamepad_axis_value(dev, axis)
{
    return tc_gamepad_on() ? gamepad_axis_value(dev, axis) : 0;
}

// Подключён ли включённый геймпад (раз в секунду): тогда экранные кнопки прячутся сами
function tc_gamepad_present()
{
    tcl_init();
    if (!global.tcl_gamepad)
        return false;
    if (--global.tcl_pad_timer <= 0)
    {
        global.tcl_pad_timer = 30;
        global.tcl_pad_present = false;
        for (var i = 0; i < gamepad_get_device_count(); i++)
        {
            if (gamepad_is_connected(i))
            {
                global.tcl_pad_present = true;
                break;
            }
        }
    }
    return global.tcl_pad_present;
}
