// Режим отладки для наблюдения с ПК (iDelta_tools\idelta_watch.py). Включается только файлом
// Documents/idelta_debug.txt — его создаёт программа на ПК по кабелю; в обычной игре ничего не делает.
// Пишет в idelta_debug_log.txt:
//   ROOM  — смена комнаты
//   STAT  — раз в секунду: комната, FPS, громкость, громкость музыки из сохранения, текущая музыка и играет ли
//   PLAY  — каждый запуск звука/музыки (имя, повтор, результат; -1 — не запустилось)
//   STREAM — каждое открытие потокового звука (музыка, переводы)
// и раз в 2 секунды — снимок экрана игры в idelta_debug_shot.png

function tcdbg_on()
{
    if (os_type != os_ios)
        return false;
    if (!variable_global_exists("tcdbg_timer"))
    {
        global.tcdbg_timer = 0;
        global.tcdbg_on = false;
        global.tcdbg_room = -1;
        global.tcdbg_stat = 0;
        global.tcdbg_shot = 0;
        global.tcdbg_names = ds_map_create();   // поток -> путь, чтобы в PLAY было видно, какая мелодия
    }
    if (--global.tcdbg_timer <= 0)
    {
        global.tcdbg_timer = 60;
        global.tcdbg_on = file_exists("idelta_debug.txt");
    }
    return global.tcdbg_on;
}

function tcdbg_log(line)
{
    var f = file_text_open_append("idelta_debug_log.txt");
    if (f < 0)
        return;
    var t = string(current_hour) + ":" + string_replace(string_format(current_minute, 2, 0), " ", "0") + ":" + string_replace(string_format(current_second, 2, 0), " ", "0");
    file_text_write_string(f, t + " " + line);
    file_text_writeln(f);
    file_text_close(f);
}

function tcdbg_sound_name(snd)
{
    if (variable_global_exists("tcdbg_names") && ds_map_exists(global.tcdbg_names, snd))
        return ds_map_find_value(global.tcdbg_names, snd);
    var n = audio_get_name(snd);
    return (is_string(n) && n != "") ? n : ("#" + string(snd));
}

function tcdbg_song(arr)
{
    // global.currentsong / global.batmusic: [поток, экземпляр]
    if (!is_array(arr) || array_length(arr) < 2)
        return "-";
    var inst = arr[1];
    var playing = is_real(inst) && inst >= 0 && audio_is_playing(inst);
    return tcdbg_sound_name(arr[0]) + (playing ? " [играет]" : " [НЕ играет]");
}

// Каждый кадр (touch_beginstep.gml)
function tcdbg_step()
{
    if (!tcdbg_on())
        return;
    if (room != global.tcdbg_room)
    {
        global.tcdbg_room = room;
        tcdbg_log("ROOM " + room_get_name(room));
    }
    if (current_time - global.tcdbg_stat < 1000)
        return;
    global.tcdbg_stat = current_time;
    var line = "STAT room=" + room_get_name(room) + " fps=" + string(fps) + " gain=" + string_format(audio_get_master_gain(0), 1, 2);
    if (variable_global_exists("flag") && is_array(global.flag) && array_length(global.flag) > 16)
        line += " music_vol=" + string(global.flag[16]);
    if (variable_global_exists("currentsong"))
        line += " | song: " + tcdbg_song(global.currentsong);
    if (variable_global_exists("batmusic"))
        line += " | battle: " + tcdbg_song(global.batmusic);
    var pl = asset_get_index("obj_mainchara");
    if (pl >= 0 && instance_exists(pl))
        line += " | kris=" + string(round(pl.x)) + "," + string(round(pl.y));
    line += " | objects=" + string(instance_count);
    tcdbg_log(line);
}

// В Draw GUI (touch_extras.gml): снимок кадра игры раз в 2 секунды
function tcdbg_draw()
{
    if (!tcdbg_on() || current_time - global.tcdbg_shot < 2000)
        return;
    global.tcdbg_shot = current_time;
    if (surface_exists(application_surface))
        surface_save(application_surface, "idelta_debug_shot.png");
}

// Все запуски звука в игре перенаправлены сюда (ios_patch.csx, шаг 8)
function tc_audio_play_sound(snd, prio, loop)
{
    var inst;
    switch (argument_count)
    {
        case 4: inst = audio_play_sound(snd, prio, loop, argument[3]); break;
        case 5: inst = audio_play_sound(snd, prio, loop, argument[3], argument[4]); break;
        case 6: inst = audio_play_sound(snd, prio, loop, argument[3], argument[4], argument[5]); break;
        default: inst = audio_play_sound(snd, prio, loop); break;
    }
    if (tcdbg_on())
        tcdbg_log("PLAY " + tcdbg_sound_name(snd) + (loop ? " (повтор)" : "") + " -> " + string(inst));
    return inst;
}

// Отметка открытого потока (вызывает tc_audio_create_stream в touch_keys.gml)
function tcdbg_stream(path, s)
{
    if (!tcdbg_on())
        return;
    ds_map_set(global.tcdbg_names, s, path);
    tcdbg_log("STREAM " + path + " exists=" + string(file_exists(path)) + " -> " + string(s));
}
