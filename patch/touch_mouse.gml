// Курсор-тачпад для мест, где игра читает мышь (бой с Майком в главе 4 и т.п.).
// На все чтения мыши в игре стоят tc_mouse_* (см. ios_patch.csx, шаг 9).
//  • когда игра читает мышь, появляется кнопка курсора (правый верхний угол)
//  • касание кнопки — открыть/закрыть тачпад; удержание — настройки (чувствительность, размер)
//  • тачпад: ведите пальцем — курсор двигается; короткое касание — левый клик;
//    касание с удержанием — зажатая левая кнопка; второй палец на тачпаде — правая кнопка;
//    за полоску сверху тачпад можно перетаскивать
// Все координаты интерфейса — в пикселях GUI. Настройки хранятся в tc_cursor.txt (не ini:
// одновременно может быть открыт только один ini, а игра пользуется своими)

function tc_mouse_init()
{
    if (variable_global_exists("tcm_ready"))
        return;
    global.tcm_ready = true;
    global.tcm_last_use = -100000;
    global.tcm_pad_open = false;
    global.tcm_settings_open = false;
    global.tcm_sens = 1.4;
    global.tcm_size = 1.0;
    global.tcm_pad_x = -1;   // центр тачпада; -1 — поставить по умолчанию
    global.tcm_pad_y = -1;
    global.tcm_cur_x = -1;   // курсор в координатах GUI
    global.tcm_cur_y = -1;
    global.tcm_owned = array_create(10, false);
    global.tcm_btn_touch = -1;
    global.tcm_btn_start = 0;
    global.tcm_btn_long = false;
    global.tcm_pad_touch = -1;
    global.tcm_pad_start = 0;
    global.tcm_pad_sx = 0;
    global.tcm_pad_sy = 0;
    global.tcm_pad_lx = 0;
    global.tcm_pad_ly = 0;
    global.tcm_pad_moved = false;
    global.tcm_pad_hold = false;
    global.tcm_drag_touch = -1;
    global.tcm_drag_dx = 0;
    global.tcm_drag_dy = 0;
    global.tcm_set_touch = -1;
    global.tcm_set_slider = -1;
    global.tcm_click_frames = 0;
    global.tcm_left = false;
    global.tcm_left_prev = false;
    global.tcm_right = false;
    global.tcm_right_prev = false;
    tc_mouse_load();
}

function tc_mouse_load()
{
    if (!file_exists("tc_cursor.txt"))
        return;
    var f = file_text_open_read("tc_cursor.txt");
    if (f < 0)
        return;
    global.tcm_sens = clamp(file_text_read_real(f), 0.3, 3);
    file_text_readln(f);
    global.tcm_size = clamp(file_text_read_real(f), 0.6, 1.6);
    file_text_readln(f);
    global.tcm_pad_x = file_text_read_real(f);
    file_text_readln(f);
    global.tcm_pad_y = file_text_read_real(f);
    file_text_close(f);
}

function tc_mouse_save()
{
    var f = file_text_open_write("tc_cursor.txt");
    if (f < 0)
        return;
    file_text_write_real(f, global.tcm_sens);
    file_text_writeln(f);
    file_text_write_real(f, global.tcm_size);
    file_text_writeln(f);
    file_text_write_real(f, global.tcm_pad_x);
    file_text_writeln(f);
    file_text_write_real(f, global.tcm_pad_y);
    file_text_close(f);
}

// Внешняя мышь на iOS: нативная часть (arch.mm) держит «нажатой» клавишу 249, пока мышь подключена,
// пишет её позицию в устройство 9, а кнопки — в клавиши 250 (левая) и 251 (правая)
function tc_mouse_external()
{
    return os_type == os_ios && keyboard_check(249);
}

// Виртуальный курсор активен: на iOS всегда (касания там и так выдаются за мышь, а нам мешают),
// на ПК — пока открыт тачпад
function tc_mouse_virtual()
{
    tc_mouse_init();
    return os_type == os_ios || global.tcm_pad_open;
}

function tc_mouse_note_use()
{
    tc_mouse_init();
    global.tcm_last_use = current_time;
}

function tc_mouse_gui_to_room(gx, gy, axis)
{
    var gw = max(1, display_get_gui_width());
    var gh = max(1, display_get_gui_height());
    var cx = 0;
    var cy = 0;
    var cw = room_width;
    var ch = room_height;
    if (view_enabled)
    {
        var cam = view_camera[0];
        if (cam >= 0)
        {
            cx = camera_get_view_x(cam);
            cy = camera_get_view_y(cam);
            cw = camera_get_view_width(cam);
            ch = camera_get_view_height(cam);
        }
    }
    return (axis == 0) ? (cx + gx / gw * cw) : (cy + gy / gh * ch);
}

function tc_mouse_x()
{
    tc_mouse_note_use();
    if (!tc_mouse_virtual())
        return mouse_x;
    return tc_mouse_gui_to_room(global.tcm_cur_x, global.tcm_cur_y, 0);
}

function tc_mouse_y()
{
    tc_mouse_note_use();
    if (!tc_mouse_virtual())
        return mouse_y;
    return tc_mouse_gui_to_room(global.tcm_cur_x, global.tcm_cur_y, 1);
}

function tc_mouse_check_button(b)
{
    tc_mouse_note_use();
    if (!tc_mouse_virtual())
        return mouse_check_button(b);
    if (b == mb_left)
        return global.tcm_left;
    if (b == mb_right)
        return global.tcm_right;
    if (b == mb_any)
        return global.tcm_left || global.tcm_right;
    return false;
}

function tc_mouse_check_button_pressed(b)
{
    tc_mouse_note_use();
    if (!tc_mouse_virtual())
        return mouse_check_button_pressed(b);
    var l = global.tcm_left && !global.tcm_left_prev;
    var r = global.tcm_right && !global.tcm_right_prev;
    if (b == mb_left)
        return l;
    if (b == mb_right)
        return r;
    if (b == mb_any)
        return l || r;
    return false;
}

function tc_mouse_check_button_released(b)
{
    tc_mouse_note_use();
    if (!tc_mouse_virtual())
        return mouse_check_button_released(b);
    var l = !global.tcm_left && global.tcm_left_prev;
    var r = !global.tcm_right && global.tcm_right_prev;
    if (b == mb_left)
        return l;
    if (b == mb_right)
        return r;
    if (b == mb_any)
        return l || r;
    return false;
}

// Касание i уже занято курсором — джойстик и кнопки Z/X/C его не берут
function tc_mouse_owns(i)
{
    tc_mouse_init();
    return global.tcm_owned[i];
}

// Геометрия: кнопка курсора, тачпад, панель настроек (всё в GUI)
function tc_mouse_layout(u, gw, gh)
{
    var L = {};
    L.btn_x = gw - 44 * u - tc_safe_r();
    L.btn_y = 44 * u;
    L.btn_r = 26 * u;
    L.pad_w = 300 * u * global.tcm_size;
    L.pad_h = 190 * u * global.tcm_size;
    L.grip_h = 26 * u;
    if (global.tcm_pad_x < 0 || global.tcm_pad_y < 0)
    {
        global.tcm_pad_x = gw / 2;
        global.tcm_pad_y = gh - L.pad_h / 2 - 24 * u;
    }
    // не даём утащить тачпад за экран
    global.tcm_pad_x = clamp(global.tcm_pad_x, L.pad_w / 2, gw - L.pad_w / 2);
    global.tcm_pad_y = clamp(global.tcm_pad_y, L.pad_h / 2 + L.grip_h, gh - L.pad_h / 2);
    L.pad_l = global.tcm_pad_x - L.pad_w / 2;
    L.pad_t = global.tcm_pad_y - L.pad_h / 2;
    L.pad_r = L.pad_l + L.pad_w;
    L.pad_b = L.pad_t + L.pad_h;
    L.set_w = 440 * u;
    L.set_h = 250 * u;
    L.set_l = gw / 2 - L.set_w / 2;
    L.set_t = gh / 2 - L.set_h / 2;
    L.sl_l = L.set_l + 40 * u;
    L.sl_r = L.set_l + L.set_w - 40 * u;
    L.sl1_y = L.set_t + 90 * u;
    L.sl2_y = L.set_t + 160 * u;
    L.ok_x = gw / 2;
    L.ok_y = L.set_t + L.set_h - 34 * u;
    L.ok_w = 120 * u;
    L.ok_h = 40 * u;
    return L;
}

function tc_mouse_step(u, gw, gh)
{
    tc_mouse_init();
    global.tcm_left_prev = global.tcm_left;
    global.tcm_right_prev = global.tcm_right;
    for (var i = 0; i < 10; i++)
        global.tcm_owned[i] = false;
    if (global.tcm_cur_x < 0)
    {
        global.tcm_cur_x = gw / 2;
        global.tcm_cur_y = gh / 2;
    }

    // Подключена внешняя мышь: курсор и кнопки берём с неё, тачпад не нужен
    if (tc_mouse_external())
    {
        global.tcm_pad_open = false;
        global.tcm_cur_x = clamp(device_mouse_x_to_gui(9), 0, gw);
        global.tcm_cur_y = clamp(device_mouse_y_to_gui(9), 0, gh);
        global.tcm_left = keyboard_check(250);
        global.tcm_right = keyboard_check(251);
        return;
    }

    var vis =global.tcm_pad_open || global.tcm_settings_open || (current_time - global.tcm_last_use < 1500);
    var L = tc_mouse_layout(u, gw, gh);

    // Отпущенные касания
    if (global.tcm_btn_touch >= 0 && !device_mouse_check_button(global.tcm_btn_touch, mb_left))
    {
        if (!global.tcm_btn_long)
        {
            global.tcm_pad_open = !global.tcm_pad_open;
            tc_mouse_save();
        }
        global.tcm_btn_touch = -1;
    }
    if (global.tcm_drag_touch >= 0 && !device_mouse_check_button(global.tcm_drag_touch, mb_left))
    {
        global.tcm_drag_touch = -1;
        tc_mouse_save();
    }
    if (global.tcm_set_touch >= 0 && !device_mouse_check_button(global.tcm_set_touch, mb_left))
    {
        global.tcm_set_touch = -1;
        global.tcm_set_slider = -1;
    }
    if (global.tcm_pad_touch >= 0 && !device_mouse_check_button(global.tcm_pad_touch, mb_left))
    {
        // короткое касание без движения — щелчок
        if (!global.tcm_pad_moved && !global.tcm_pad_hold && current_time - global.tcm_pad_start < 300)
            global.tcm_click_frames = 3;
        global.tcm_pad_touch = -1;
        global.tcm_pad_hold = false;
    }

    // Новые касания
    for (var i = 0; i < 10; i++)
    {
        if (!device_mouse_check_button_pressed(i, mb_left))
            continue;
        var tx = device_mouse_x_to_gui(i);
        var ty = device_mouse_y_to_gui(i);
        if (global.tcm_settings_open)
        {
            if (point_in_rectangle(tx, ty, L.ok_x - L.ok_w / 2, L.ok_y - L.ok_h / 2, L.ok_x + L.ok_w / 2, L.ok_y + L.ok_h / 2))
            {
                global.tcm_settings_open = false;
                tc_mouse_save();
            }
            else if (point_in_rectangle(tx, ty, L.set_l, L.set_t, L.set_l + L.set_w, L.set_t + L.set_h))
            {
                global.tcm_set_touch = i;
                global.tcm_set_slider = (abs(ty - L.sl1_y) < abs(ty - L.sl2_y)) ? 1 : 2;
            }
            global.tcm_owned[i] = true;
            continue;
        }
        if (vis && point_distance(tx, ty, L.btn_x, L.btn_y) < L.btn_r * 1.3)
        {
            global.tcm_btn_touch = i;
            global.tcm_btn_start = current_time;
            global.tcm_btn_long = false;
            global.tcm_owned[i] = true;
            continue;
        }
        if (global.tcm_pad_open && point_in_rectangle(tx, ty, L.pad_l, L.pad_t - L.grip_h, L.pad_r, L.pad_t))
        {
            global.tcm_drag_touch = i;
            global.tcm_drag_dx = global.tcm_pad_x - tx;
            global.tcm_drag_dy = global.tcm_pad_y - ty;
            global.tcm_owned[i] = true;
            continue;
        }
        if (global.tcm_pad_open && point_in_rectangle(tx, ty, L.pad_l, L.pad_t, L.pad_r, L.pad_b))
        {
            if (global.tcm_pad_touch < 0)
            {
                global.tcm_pad_touch = i;
                global.tcm_pad_start = current_time;
                global.tcm_pad_sx = tx;
                global.tcm_pad_sy = ty;
                global.tcm_pad_lx = tx;
                global.tcm_pad_ly = ty;
                global.tcm_pad_moved = false;
                global.tcm_pad_hold = false;
            }
            global.tcm_owned[i] = true;
        }
    }

    // Удерживаемые касания
    if (global.tcm_btn_touch >= 0)
    {
        global.tcm_owned[global.tcm_btn_touch] = true;
        if (!global.tcm_btn_long && current_time - global.tcm_btn_start > 600)
        {
            global.tcm_btn_long = true;
            global.tcm_settings_open = true;
        }
    }
    if (global.tcm_drag_touch >= 0)
    {
        global.tcm_owned[global.tcm_drag_touch] = true;
        global.tcm_pad_x = device_mouse_x_to_gui(global.tcm_drag_touch) + global.tcm_drag_dx;
        global.tcm_pad_y = device_mouse_y_to_gui(global.tcm_drag_touch) + global.tcm_drag_dy;
    }
    if (global.tcm_set_touch >= 0)
    {
        global.tcm_owned[global.tcm_set_touch] = true;
        var t = clamp((device_mouse_x_to_gui(global.tcm_set_touch) - L.sl_l) / (L.sl_r - L.sl_l), 0, 1);
        if (global.tcm_set_slider == 1)
            global.tcm_sens = lerp(0.3, 3, t);
        else if (global.tcm_set_slider == 2)
            global.tcm_size = lerp(0.6, 1.6, t);
    }
    var second_finger = false;
    if (global.tcm_pad_touch >= 0)
    {
        var pt = global.tcm_pad_touch;
        global.tcm_owned[pt] = true;
        var px = device_mouse_x_to_gui(pt);
        var py = device_mouse_y_to_gui(pt);
        // Относительное движение, как на тачпаде ноутбука
        global.tcm_cur_x = clamp(global.tcm_cur_x + (px - global.tcm_pad_lx) * global.tcm_sens, 0, gw);
        global.tcm_cur_y = clamp(global.tcm_cur_y + (py - global.tcm_pad_ly) * global.tcm_sens, 0, gh);
        global.tcm_pad_lx = px;
        global.tcm_pad_ly = py;
        if (point_distance(px, py, global.tcm_pad_sx, global.tcm_pad_sy) > 10 * u)
            global.tcm_pad_moved = true;
        // долгое касание на месте — зажатая левая кнопка (можно тащить)
        if (!global.tcm_pad_moved && current_time - global.tcm_pad_start > 400)
            global.tcm_pad_hold = true;
        // второй палец на тачпаде — правая кнопка
        for (var j = 0; j < 10; j++)
        {
            if (j == pt || !device_mouse_check_button(j, mb_left))
                continue;
            var jx = device_mouse_x_to_gui(j);
            var jy = device_mouse_y_to_gui(j);
            if (point_in_rectangle(jx, jy, L.pad_l, L.pad_t, L.pad_r, L.pad_b))
            {
                second_finger = true;
                global.tcm_owned[j] = true;
            }
        }
    }

    if (global.tcm_click_frames > 0)
        global.tcm_click_frames--;
    global.tcm_left = global.tcm_pad_hold || global.tcm_click_frames > 0;
    global.tcm_right = second_finger;
}

// Шрифт с кириллицей: TTF русификатора, если он загружен; иначе — встроенный
// Шрифт с кириллицей из русификатора; -1 — интерфейс порта на английском (выбран английский язык)
function tc_mouse_font()
{
    // Русский интерфейс порта — только если русский перевод реально установлен (в нём шрифт с кириллицей).
    // Иначе (публичная версия без русификатора) русские надписи рисовались шрифтом без кириллицы — пустые блоки
    if (!ios_lang_is_ru() || !ios_lang_ru_installed())
        return -1;
    if (variable_global_exists("font_map") && ds_exists(global.font_map, ds_type_map))
    {
        var f = ds_map_find_value(global.font_map, "fnt_main");
        if (!is_undefined(f) && font_exists(f))
            return f;
    }
    return -1;
}

function tc_mouse_draw(u, gw, gh)
{
    tc_mouse_init();
    // С внешней мышью рисуем только курсор-сердечко, пока игра пользуется мышью
    if (tc_mouse_external())
    {
        if (current_time - global.tcm_last_use < 1500)
        {
            var espr = asset_get_index("spr_heart");
            if (espr >= 0 && sprite_exists(espr))
            {
                var es = 1.5 * u;
                draw_sprite_ext(espr, 0, global.tcm_cur_x - sprite_get_width(espr) * es / 2, global.tcm_cur_y - sprite_get_height(espr) * es / 2, es, es, 0, c_white, 1);
            }
        }
        return;
    }
    var vis =global.tcm_pad_open || global.tcm_settings_open || (current_time - global.tcm_last_use < 1500);
    if (!vis)
        return;
    var L = tc_mouse_layout(u, gw, gh);
    var ru_font = tc_mouse_font();
    var ru = ru_font >= 0;
    draw_set_halign(fa_center);
    draw_set_valign(fa_middle);

    // Кнопка курсора
    var on = global.tcm_pad_open;
    draw_set_colour(c_white);
    tcd_disc(L.btn_x, L.btn_y, L.btn_r, on, c_white, u);
    draw_set_colour(c_white);
    draw_set_alpha(on ? 1 : 0.8);
    // значок стрелки-курсора
    var ax = L.btn_x - 7 * u;
    var ay = L.btn_y - 11 * u;
    draw_triangle(ax, ay, ax, ay + 20 * u, ax + 14 * u, ay + 14 * u, false);

    // Подсказка в углу
    if (!global.tcm_settings_open)
    {
        draw_set_font(ru ? ru_font : -1);
        draw_set_halign(fa_left);
        draw_set_valign(fa_top);
        draw_set_alpha(0.45);
        draw_text_transformed(60 * u, 8 * u, ru ? "Для настройки курсора зажмите кнопку" : "Hold the cursor button for settings", u * 0.6, u * 0.6, 0);
        draw_set_halign(fa_center);
        draw_set_valign(fa_middle);
    }

    // Тачпад
    if (global.tcm_pad_open && !global.tcm_settings_open)
    {
        draw_set_colour(c_black);
        draw_set_alpha(0.25);
        draw_roundrect_ext(L.pad_l, L.pad_t, L.pad_r, L.pad_b, 14 * u, 14 * u, false);
        draw_set_colour(c_white);
        draw_set_alpha(global.tcm_pad_touch >= 0 ? 0.7 : 0.4);
        draw_roundrect_ext(L.pad_l, L.pad_t, L.pad_r, L.pad_b, 14 * u, 14 * u, true);
        // полоска для перетаскивания
        draw_set_alpha(global.tcm_drag_touch >= 0 ? 0.6 : 0.3);
        draw_roundrect_ext(L.pad_l + L.pad_w * 0.3, L.pad_t - L.grip_h + 6 * u, L.pad_r - L.pad_w * 0.3, L.pad_t - 6 * u, 6 * u, 6 * u, false);
    }

    // Курсор: сердечко из спрайтов самой игры
    if (global.tcm_pad_open || os_type == os_ios)
    {
        var spr = asset_get_index("spr_heart");
        draw_set_alpha(1);
        if (spr >= 0 && sprite_exists(spr))
        {
            var s = 1.5 * u;
            draw_sprite_ext(spr, 0, global.tcm_cur_x - sprite_get_width(spr) * s / 2, global.tcm_cur_y - sprite_get_height(spr) * s / 2, s, s, 0, c_white, 1);
        }
        else
        {
            draw_set_colour(c_red);
            draw_circle(global.tcm_cur_x, global.tcm_cur_y, 8 * u, false);
        }
    }

    // Настройки
    if (global.tcm_settings_open)
    {
        draw_set_colour(c_black);
        draw_set_alpha(0.85);
        draw_roundrect_ext(L.set_l, L.set_t, L.set_l + L.set_w, L.set_t + L.set_h, 16 * u, 16 * u, false);
        draw_set_colour(c_white);
        draw_set_alpha(1);
        draw_roundrect_ext(L.set_l, L.set_t, L.set_l + L.set_w, L.set_t + L.set_h, 16 * u, 16 * u, true);
        draw_set_font(ru ? ru_font : -1);
        draw_text_transformed(L.set_l + L.set_w / 2, L.set_t + 28 * u, ru ? "Курсор" : "Cursor", u, u, 0);
        var names = ru ? ["Чувствительность", "Размер тачпада"] : ["Sensitivity", "Touchpad size"];
        var vals = [(global.tcm_sens - 0.3) / 2.7, (global.tcm_size - 0.6) / 1.0];
        var ys = [L.sl1_y, L.sl2_y];
        var shown = [string_format(global.tcm_sens, 1, 1), string_format(global.tcm_size, 1, 1)];
        for (var k = 0; k < 2; k++)
        {
            draw_set_alpha(0.8);
            draw_text_transformed(L.set_l + L.set_w / 2, ys[k] - 22 * u, names[k] + ": " + shown[k], u * 0.7, u * 0.7, 0);
            draw_set_alpha(0.4);
            draw_line_width(L.sl_l, ys[k], L.sl_r, ys[k], 4 * u);
            draw_set_alpha(1);
            draw_circle(lerp(L.sl_l, L.sl_r, clamp(vals[k], 0, 1)), ys[k], 12 * u, false);
        }
        draw_set_alpha(0.3);
        draw_roundrect_ext(L.ok_x - L.ok_w / 2, L.ok_y - L.ok_h / 2, L.ok_x + L.ok_w / 2, L.ok_y + L.ok_h / 2, 10 * u, 10 * u, false);
        draw_set_alpha(1);
        draw_text_transformed(L.ok_x, L.ok_y, ru ? "Готово" : "Done", u * 0.8, u * 0.8, 0);
    }
}
