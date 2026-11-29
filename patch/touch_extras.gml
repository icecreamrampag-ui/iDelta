// «Ещё функции» в «Настройках порта» — всё выключено по умолчанию, настройки в tc_layout.txt (touch_layout.gml):
//   вибрация при нажатии — сама вибрация в arch.mm (по файлу idelta_haptics.txt), здесь только переключатель
//   счётчик FPS и заряда — заряд пишет arch.mm в idelta_battery.txt ("процент заряжается")
//   кнопка скриншота — кадр игры без кнопок (application_surface) -> idelta_shot.png, arch.mm кладёт его в «Фото»
//   экспорт/импорт сохранений — команда в idelta_saves_cmd.txt, arch.mm копирует файлы в/из Documents/iDelta_saves

function tcx_init()
{
    if (variable_global_exists("tcx_ready"))
        return;
    global.tcx_ready = true;
    global.tcx_shot_touch = -1;
    global.tcx_shot_pending = false;
    global.tcx_flash = 0;          // белая вспышка после скриншота
    global.tcx_msg = "";
    global.tcx_msg_until = 0;
    global.tcx_wait_saves = false;
    global.tcx_poll = 0;
    global.tcx_battery = "";
    global.tcx_pad_touch = -1;
    global.tcx_pad_slider = 0;
    global.tcx_bg = false;
    global.tcx_bg_gain = 1;
    global.tcx_launcher_wait = 0;
}

function tcx_toast(text)
{
    global.tcx_msg = text;
    global.tcx_msg_until = current_time + 3500;
}

function tcx_layout(u, gw, gh)
{
    var L = {};
    L.shot_x = gw - 164 * u - tc_safe_r();   // слева от кнопок микрофона и курсора
    L.shot_y = 44 * u;
    L.shot_r = 26 * u;
    return L;
}

function tcx_ru()
{
    return tc_mouse_font() >= 0;
}

// Вызывается каждый кадр до остального управления: касание кнопки скриншота никому больше не достаётся
function tcx_step(u, gw, gh)
{
    tcl_init();
    tcx_init();
    var L = tcx_layout(u, gw, gh);

    if (global.tcx_shot_touch >= 0 && !device_mouse_check_button(global.tcx_shot_touch, mb_left))
        global.tcx_shot_touch = -1;
    if (global.tcl_shot && !global.tcl_menu && !global.tcl_edit && !tcl_controls_hidden())
    {
        for (var i = 0; i < 10; i++)
        {
            if (device_mouse_check_button_pressed(i, mb_left) && !global.tcm_owned[i]
                && point_distance(device_mouse_x_to_gui(i), device_mouse_y_to_gui(i), L.shot_x, L.shot_y) < L.shot_r * 1.3)
            {
                global.tcx_shot_touch = i;
                global.tcx_shot_pending = true;  // снимаем в Draw GUI, когда кадр игры уже нарисован
            }
        }
    }
    if (global.tcx_shot_touch >= 0)
        global.tcm_owned[global.tcx_shot_touch] = true;

    tcx_keys_step(u, gw, gh);  // F1 / Esc / Enter

    // Пауза при сворачивании: перед остановкой кадров arch.mm держит «нажатой» клавишу 252 — глушим звук,
    // после возврата отпускает — возвращаем громкость
    // Лаунчер iDelta открыт (arch.mm держит ту же клавишу 252) — тоже без звука. После «Выйти» ждём, пока
    // лаунчер появится и нажмёт 252, и не возвращаем звук раньше времени
    if (os_type == os_ios)
    {
        var bg = keyboard_check(252);
        if (bg)
            global.tcx_launcher_wait = 0;
        else if (global.tcx_launcher_wait > 0)
            global.tcx_launcher_wait--;
        if (bg && !global.tcx_bg)
        {
            global.tcx_bg = true;
            global.tcx_bg_gain = audio_get_master_gain(0);
            audio_master_gain(0);
        }
        else if (!bg && global.tcx_bg && global.tcx_launcher_wait <= 0)
        {
            global.tcx_bg = false;
            audio_master_gain(global.tcx_bg_gain);
        }
    }

    // Раз в полсекунды: ответ на экспорт/импорт и заряд батареи
    if (--global.tcx_poll > 0)
        return;
    global.tcx_poll = 15;
    if (global.tcx_wait_saves && file_exists("idelta_saves_result.txt"))
    {
        var f = file_text_open_read("idelta_saves_result.txt");
        var res = (f >= 0) ? file_text_read_string(f) : "";
        if (f >= 0)
            file_text_close(f);
        file_delete("idelta_saves_result.txt");
        global.tcx_wait_saves = false;
        var ru = tcx_ru();
        var n = string_digits(res);
        if (string_pos("export", res) == 1)
            tcx_toast(ru ? "Сохранено файлов: " + n + " — «Файлы» → iDelta → iDelta_saves" : "Exported " + n + " files to iDelta_saves");
        else if (string_pos("import", res) == 1 && real("0" + n) > 0)
            tcx_toast(ru ? "Загружено файлов: " + n + ". Перезапустите главу, чтобы игра их увидела" : "Imported " + n + " files. Restart the chapter");
        else
            tcx_toast(ru ? "В папке iDelta_saves нет сохранений" : "No saves in iDelta_saves");
    }
    if (global.tcl_fps && file_exists("idelta_battery.txt"))
    {
        var bf = file_text_open_read("idelta_battery.txt");
        if (bf >= 0)
        {
            var lvl = file_text_read_real(bf);
            var chg = file_text_read_real(bf);
            file_text_close(bf);
            global.tcx_battery = (lvl >= 0) ? string(round(lvl)) + "%" + (chg > 0 ? "+" : "") : "";
        }
    }
}

function tcx_draw(u, gw, gh)
{
    tcl_init();
    tcx_init();
    var L = tcx_layout(u, gw, gh);
    var ru = tcx_ru();

    tcdbg_draw();  // снимок для наблюдения с ПК (touch_debug.gml)

    if (global.tcx_shot_pending)
    {
        global.tcx_shot_pending = false;
        // application_surface — только кадр игры, без кнопок и интерфейса порта
        if (surface_exists(application_surface))
            surface_save(application_surface, "idelta_shot.png");
        else
            screen_save("idelta_shot.png");
        global.tcx_flash = 1;
        tcx_toast(ru ? "Скриншот сохранён в «Фото»" : "Screenshot saved to Photos");
    }
    if (global.tcx_flash > 0)
    {
        draw_set_colour(c_white);
        draw_set_alpha(global.tcx_flash * 0.6);
        draw_rectangle(0, 0, gw, gh, false);
        global.tcx_flash = max(0, global.tcx_flash - 0.15);
    }

    tcx_keys_draw_buttons(u);  // F1 / Esc / Enter

    draw_set_font(ru ? tc_mouse_font() : -1);
    draw_set_colour(c_white);
    draw_set_halign(fa_center);
    draw_set_valign(fa_middle);

    // Кнопка скриншота: фотоаппарат
    if (global.tcl_shot && !global.tcl_edit && !tcl_controls_hidden())
    {
        var on = global.tcx_shot_touch >= 0;
        tcd_disc(L.shot_x, L.shot_y, L.shot_r, on, c_white, u);
        draw_set_colour(c_white);
        draw_set_alpha(tca(on ? 1 : 0.6));
        draw_roundrect_ext(L.shot_x - 13 * u, L.shot_y - 8 * u, L.shot_x + 13 * u, L.shot_y + 10 * u, 4 * u, 4 * u, true);
        draw_rectangle(L.shot_x - 5 * u, L.shot_y - 12 * u, L.shot_x + 5 * u, L.shot_y - 8 * u, false);
        draw_circle(L.shot_x, L.shot_y + 1 * u, 5 * u, true);
    }

    // FPS и заряд — по центру сверху
    if (global.tcl_fps)
    {
        var info = string(fps) + " FPS" + (global.tcx_battery != "" ? "   " + global.tcx_battery : "");
        draw_set_colour(c_black);
        draw_set_alpha(0.45);
        draw_roundrect_ext(gw / 2 - 70 * u, 6 * u, gw / 2 + 70 * u, 30 * u, 8 * u, 8 * u, false);
        draw_set_colour(fps < 25 ? c_orange : c_white);
        draw_set_alpha(0.9);
        draw_text_transformed(gw / 2, 18 * u, info, u * 0.55, u * 0.55, 0);
        draw_set_colour(c_white);
    }

    // Сообщение внизу экрана
    if (current_time < global.tcx_msg_until && global.tcx_msg != "")
    {
        draw_set_colour(c_black);
        draw_set_alpha(0.7);
        var mw = 300 * u;
        draw_roundrect_ext(gw / 2 - mw, gh - 96 * u, gw / 2 + mw, gh - 64 * u, 10 * u, 10 * u, false);
        draw_set_colour(c_white);
        draw_set_alpha(1);
        draw_text_transformed(gw / 2, gh - 80 * u, global.tcx_msg, u * 0.55, u * 0.55, 0);
    }
}

// Страница «Ещё функции»: b1 вибрация, b2 FPS, b3 скриншот, b5 экспорт | импорт (две половинки),
// b6 пауза при сворачивании, al_y «Доп. кнопки ›», b7 смена главы, b4 назад
function tcx_menu_tap(tx, ty, L, gw)
{
    tcx_init();
    var ru = tcx_ru();
    var u = L.bh / 36;
    var half = L.bw / 2 - 6 * u;
    if (tcl_in_button(tx, ty, gw / 2, L.b1_y, L.bw, L.bh))
    {
        global.tcl_haptics = !global.tcl_haptics;
        tcl_save();
    }
    else if (tcl_in_button(tx, ty, gw / 2, L.b2_y, L.bw, L.bh))
    {
        global.tcl_fps = !global.tcl_fps;
        global.tcx_poll = 0;
        tcl_save();
    }
    else if (tcl_in_button(tx, ty, gw / 2, L.b3_y, L.bw, L.bh))
    {
        global.tcl_shot = !global.tcl_shot;
        tcl_save();
    }
    else if (os_type == os_ios && tcl_in_button(tx, ty, gw / 2, L.b5_y, L.bw, L.bh))
    {
        var is_export = tx < gw / 2;
        file_delete("idelta_saves_result.txt");
        ios_write_file("idelta_saves_cmd.txt", is_export ? "export" : "import");
        global.tcx_wait_saves = true;
        global.tcx_poll = 0;
        tcx_toast(ru ? (is_export ? "Сохраняю…" : "Загружаю…") : (is_export ? "Exporting..." : "Importing..."));
    }
    else if (tcl_in_button(tx, ty, gw / 2, L.b6_y, L.bw, L.bh))
    {
        global.tcl_pause = !global.tcl_pause;
        tcl_save();
    }
    else if (tcl_in_button(tx, ty, gw / 2, L.al_y, L.bw, L.bh))
        global.tcl_page = 3;  // «Доп. кнопки»
    else if (tcl_in_button(tx, ty, gw / 2, L.b7_y, L.bw, L.bh))
    {
        global.tcl_relaunch = !global.tcl_relaunch;
        tcl_save();
    }
    else if (tcl_in_button(tx, ty, gw / 2, L.b4_y, L.bw, L.bh))
        global.tcl_page = 0;
}

function tcx_row(u, gw, cx, y, w, h, text)
{
    draw_set_alpha(0.25);
    draw_roundrect_ext(cx - w / 2, y - h / 2, cx + w / 2, y + h / 2, 10 * u, 10 * u, false);
    draw_set_alpha(1);
    draw_text_transformed(cx, y, text, u * 0.65, u * 0.65, 0);
}

function tcx_menu_draw(u, gw, L, ru)
{
    var labels = ru
        ? ["Вибрация при нажатии: " + tcx_onoff(global.tcl_haptics, ru), "FPS и заряд: " + tcx_onoff(global.tcl_fps, ru),
           "Кнопка скриншота: " + tcx_onoff(global.tcl_shot, ru), "Пауза при сворачивании: " + tcx_onoff(global.tcl_pause, ru),
           "Доп. кнопки  ›", "Смена главы: " + (global.tcl_relaunch ? "авто (джейлбрейк/TrollStore)" : "обычная"), "Назад"]
        : ["Vibrate on press: " + tcx_onoff(global.tcl_haptics, ru), "FPS and battery: " + tcx_onoff(global.tcl_fps, ru),
           "Screenshot button: " + tcx_onoff(global.tcl_shot, ru), "Pause when minimized: " + tcx_onoff(global.tcl_pause, ru),
           "Extra buttons  >", "Chapter switch: " + (global.tcl_relaunch ? "auto (jailbreak/TrollStore)" : "normal"), "Back"];
    var ys = [L.b1_y, L.b2_y, L.b3_y, L.b6_y, L.al_y, L.b7_y, L.b4_y];
    for (var k = 0; k < 7; k++)
        tcx_row(u, gw, gw / 2, ys[k], L.bw, L.bh, labels[k]);
    var half = L.bw / 2 - 6 * u;
    tcx_row(u, gw, gw / 2 - L.bw / 4 - 3 * u, L.b5_y, half, L.bh, ru ? "Экспорт сохр." : "Export saves");
    tcx_row(u, gw, gw / 2 + L.bw / 4 + 3 * u, L.b5_y, half, L.bh, ru ? "Импорт сохр." : "Import saves");
    if (current_time < global.tcx_msg_until && global.tcx_msg != "")
    {
        draw_set_alpha(1);
        draw_text_transformed(gw / 2, L.t + L.h - 9 * u, global.tcx_msg, u * 0.45, u * 0.45, 0);
    }
}

// ---- Доп. кнопки слева под шестерёнкой: F1 (в главе 2 — бой со Спамтоном и Спамтоном NEO), Esc, Enter ----
// Работают как клавиши: tc_touch_key (touch_keys.gml) смотрит и на них

function tcx_key_list()
{
    // [код клавиши, подпись, показывать сейчас]
    var ch = variable_global_exists("chapter") ? global.chapter : 0;
    return [[vk_f1, "F1", global.tcl_key_f1 && ch == 2], [vk_escape, "Esc", global.tcl_key_esc], [vk_enter, "Enter", global.tcl_key_enter]];
}

function tcx_keys_step(u, gw, gh)
{
    var list = tcx_key_list();
    var n = array_length(list);
    if (!variable_global_exists("tcx_kheld"))
    {
        global.tcx_kheld = array_create(n, false);
        global.tcx_kcodes = array_create(n, 0);
    }
    var down = array_create(n, false);
    var pressed = array_create(n, false);
    var released = array_create(n, false);
    var active = !global.tcl_menu && !global.tcl_edit && !tcl_controls_hidden();
    var slot = 0;
    for (var k = 0; k < n; k++)
    {
        global.tcx_kcodes[k] = list[k][0];
        if (!active || !list[k][2])
            continue;
        var bx = 34 * u + tc_safe_l();
        var by = 84 * u + slot * 46 * u;
        slot++;
        for (var i = 0; i < 10; i++)
        {
            if (!device_mouse_check_button(i, mb_left) || (global.tcm_owned[i] && !device_mouse_check_button_pressed(i, mb_left)))
                continue;
            if (point_in_rectangle(device_mouse_x_to_gui(i), device_mouse_y_to_gui(i), bx - 24 * u, by - 20 * u, bx + 24 * u, by + 20 * u))
            {
                down[k] = true;
                if (device_mouse_check_button_pressed(i, mb_left))
                    pressed[k] = true;
                global.tcm_owned[i] = true;
            }
        }
    }
    for (var k = 0; k < n; k++)
    {
        if (pressed[k])
            down[k] = true;
        if (!global.tcx_kheld[k] && down[k])
            pressed[k] = true;
        released[k] = global.tcx_kheld[k] && !down[k];
    }
    global.tcx_kheld = down;
    global.tcx_kpressed = pressed;
    global.tcx_kreleased = released;
}

function tcx_keys_draw_buttons(u)
{
    if (global.tcl_menu || global.tcl_edit || tcl_controls_hidden() || !variable_global_exists("tcx_kheld"))
        return;
    var list = tcx_key_list();
    var slot = 0;
    draw_set_font(-1);
    draw_set_halign(fa_center);
    draw_set_valign(fa_middle);
    draw_set_colour(c_white);
    for (var k = 0; k < array_length(list); k++)
    {
        if (!list[k][2])
            continue;
        var bx = 34 * u + tc_safe_l();
        var by = 84 * u + slot * 46 * u;
        slot++;
        var on = global.tcx_kheld[k];
        draw_set_alpha(tca(on ? 0.5 : 0.15));
        draw_roundrect_ext(bx - 22 * u, by - 17 * u, bx + 22 * u, by + 17 * u, 8 * u, 8 * u, false);
        draw_set_alpha(tca(on ? 0.85 : 0.4));
        draw_roundrect_ext(bx - 22 * u, by - 17 * u, bx + 22 * u, by + 17 * u, 8 * u, 8 * u, true);
        draw_set_alpha(tca(on ? 1 : 0.7));
        draw_text_transformed(bx, by, list[k][1], u * 0.9, u * 0.9, 0);
    }
}

// Нажата ли доп. кнопка с этим кодом клавиши (mode как в tc_touch_key)
function tcx_key_state(key, mode)
{
    if (!variable_global_exists("tcx_kpressed"))
        return false;
    var states = (mode == 0) ? global.tcx_kheld : ((mode == 1) ? global.tcx_kpressed : global.tcx_kreleased);
    for (var k = 0; k < array_length(global.tcx_kcodes); k++)
    {
        if (global.tcx_kcodes[k] == key && states[k])
            return true;
    }
    return false;
}

// Страница «Доп. кнопки»: b1 F1, b2 Esc, b3 Enter, назад — b4
function tcx_keys_tap(tx, ty, L, gw)
{
    if (tcl_in_button(tx, ty, gw / 2, L.b1_y, L.bw, L.bh))
        global.tcl_key_f1 = !global.tcl_key_f1;
    else if (tcl_in_button(tx, ty, gw / 2, L.b2_y, L.bw, L.bh))
        global.tcl_key_esc = !global.tcl_key_esc;
    else if (tcl_in_button(tx, ty, gw / 2, L.b3_y, L.bw, L.bh))
        global.tcl_key_enter = !global.tcl_key_enter;
    else if (tcl_in_button(tx, ty, gw / 2, L.b4_y, L.bw, L.bh))
    {
        global.tcl_page = 1;
        return;
    }
    else
        return;
    tcl_save();
}

function tcx_keys_draw(u, gw, L, ru)
{
    var labels = ru
        ? ["F1 в главе 2 (Спамтон): " + tcx_onoff(global.tcl_key_f1, ru), "Esc: " + tcx_onoff(global.tcl_key_esc, ru), "Enter: " + tcx_onoff(global.tcl_key_enter, ru), "Назад"]
        : ["F1 in Chapter 2 (Spamton): " + tcx_onoff(global.tcl_key_f1, ru), "Esc: " + tcx_onoff(global.tcl_key_esc, ru), "Enter: " + tcx_onoff(global.tcl_key_enter, ru), "Back"];
    var ys = [L.b1_y, L.b2_y, L.b3_y, L.b4_y];
    for (var k = 0; k < 4; k++)
        tcx_row(u, gw, gw / 2, ys[k], L.bw, L.bh, labels[k]);
    draw_set_alpha(0.6);
    draw_text_transformed(gw / 2, L.b5_y + 10 * u, ru ? "Кнопки появятся слева под шестерёнкой" : "Buttons appear on the left, under the gear", u * 0.5, u * 0.5, 0);
}
function tcx_onoff(v, ru)
{
    return v ? (ru ? "вкл" : "on") : (ru ? "выкл" : "off");
}

// «Настройки геймпада» (страница 2 меню): вкл/выкл и чувствительность курсора от стика и тачпада DualSense.
// Строки: переключатель — b1, ползунок стика — b3, ползунок тачпада — b6, назад — b4
function tcx_pad_tap(i, tx, ty, L, gw, u)
{
    tcx_init();
    if (tcl_in_button(tx, ty, gw / 2, L.b1_y, L.bw, L.bh))
    {
        global.tcl_gamepad = !global.tcl_gamepad;
        global.tcl_pad_timer = 0;
        tcl_save();
    }
    else if (abs(ty - (L.b3_y + 6 * u)) < 26 * u && tx > L.al_l - 30 * u && tx < L.al_r + 30 * u)
    {
        global.tcx_pad_touch = i;
        global.tcx_pad_slider = 0;
    }
    else if (abs(ty - (L.b6_y + 6 * u)) < 26 * u && tx > L.al_l - 30 * u && tx < L.al_r + 30 * u)
    {
        global.tcx_pad_touch = i;
        global.tcx_pad_slider = 1;
    }
    else if (tcl_in_button(tx, ty, gw / 2, L.b4_y, L.bw, L.bh))
        global.tcl_page = 0;
}

function tcx_pad_drag(L, gw)
{
    tcx_init();
    if (global.tcx_pad_touch < 0)
        return;
    if (!device_mouse_check_button(global.tcx_pad_touch, mb_left))
    {
        global.tcx_pad_touch = -1;
        tcl_save();
        return;
    }
    global.tcm_owned[global.tcx_pad_touch] = true;
    var t = clamp((device_mouse_x_to_gui(global.tcx_pad_touch) - L.al_l) / (L.al_r - L.al_l), 0, 1);
    var v = lerp(0.25, 3, t);
    if (global.tcx_pad_slider == 0)
        global.tcl_stick_sens = v;
    else
        global.tcl_tp_sens = v;
}

function tcx_pad_slider_draw(u, gw, L, y, text, v)
{
    draw_set_alpha(0.8);
    draw_text_transformed(gw / 2, y - 18 * u, text + ": " + string(round(v * 100)) + "%", u * 0.6, u * 0.6, 0);
    draw_set_alpha(0.4);
    draw_line_width(L.al_l, y + 6 * u, L.al_r, y + 6 * u, 4 * u);
    draw_set_alpha(1);
    draw_circle(lerp(L.al_l, L.al_r, (v - 0.25) / 2.75), y + 6 * u, 12 * u, false);
}

function tcx_pad_draw(u, gw, L, ru)
{
    var pad = global.tcl_gamepad ? (tc_gamepad_present() ? (ru ? "вкл (подключён)" : "on (connected)") : (ru ? "вкл" : "on")) : (ru ? "выкл" : "off");
    var rows = [L.b1_y, L.b4_y];
    var labels = ru ? ["Геймпад: " + pad, "Назад"] : ["Gamepad: " + pad, "Back"];
    for (var k = 0; k < 2; k++)
    {
        draw_set_alpha(0.25);
        draw_roundrect_ext(gw / 2 - L.bw / 2, rows[k] - L.bh / 2, gw / 2 + L.bw / 2, rows[k] + L.bh / 2, 10 * u, 10 * u, false);
        draw_set_alpha(1);
        draw_text_transformed(gw / 2, rows[k], labels[k], u * 0.65, u * 0.65, 0);
    }
    tcx_pad_slider_draw(u, gw, L, L.b3_y, ru ? "Чувствительность стика (курсор)" : "Stick sensitivity (cursor)", global.tcl_stick_sens);
    tcx_pad_slider_draw(u, gw, L, L.b6_y, ru ? "Чувствительность тачпада DualSense" : "DualSense touchpad sensitivity", global.tcl_tp_sens);
    draw_set_alpha(0.6);
    draw_text_transformed(gw / 2, L.al_y + 10 * u, ru ? "Тачпад и правый стик двигают курсор там, где игре нужна мышь" : "Touchpad and right stick move the cursor where the game uses the mouse", u * 0.5, u * 0.5, 0);
}