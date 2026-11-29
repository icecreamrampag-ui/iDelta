// Кнопка микрофона: появляется, пока игра пишет звук с микрофона (бой с Майком в главе 4).
// Касание — панель настроек: вывод звука (основной / разговорный динамик), громкость игры,
// чувствительность микрофона. Сохраняется в tc_mic.txt; выбор динамика нативная часть приложения
// (arch.mm) читает из idelta_audio.txt

function tc_mic_init()
{
    if (variable_global_exists("tcmic_ready"))
        return;
    global.tcmic_ready = true;
    global.tcmic_recording = false;
    global.tcmic_open = false;
    global.tcmic_output = 0;   // 0 — основной динамик, 1 — разговорный
    global.tcmic_volume = 1;
    global.tcmic_sens = -1;    // -1 — не трогать настройку игры
    global.tcmic_touch = -1;
    global.tcmic_slider = -1;
    if (file_exists("tc_mic.txt"))
    {
        var f = file_text_open_read("tc_mic.txt");
        if (f >= 0)
        {
            global.tcmic_output = clamp(round(file_text_read_real(f)), 0, 1);
            file_text_readln(f);
            global.tcmic_volume = clamp(file_text_read_real(f), 0, 1);
            file_text_readln(f);
            global.tcmic_sens = file_text_read_real(f);
            file_text_close(f);
        }
    }
    tc_mic_apply();
}

function tc_mic_apply()
{
    audio_master_gain(global.tcmic_volume);
    if (global.tcmic_sens > 0)
        global.mic_sensitivity = global.tcmic_sens;
    ios_write_file("idelta_audio.txt", string(global.tcmic_output));
}

function tc_mic_save()
{
    var f = file_text_open_write("tc_mic.txt");
    if (f < 0)
        return;
    file_text_write_real(f, global.tcmic_output);
    file_text_writeln(f);
    file_text_write_real(f, global.tcmic_volume);
    file_text_writeln(f);
    file_text_write_real(f, global.tcmic_sens);
    file_text_close(f);
}

// На них перенаправлены audio_start_recording / audio_stop_recording во всей игре
function tc_audio_start_recording(dev)
{
    tc_mic_init();
    global.tcmic_recording = true;
    if (global.tcmic_sens > 0)
        global.mic_sensitivity = global.tcmic_sens;
    return audio_start_recording(dev);
}

function tc_audio_stop_recording(rec)
{
    tc_mic_init();
    global.tcmic_recording = false;
    global.tcmic_open = false;
    return audio_stop_recording(rec);
}

function tc_mic_layout(u, gw, gh)
{
    var L = {};
    L.btn_x = gw - 104 * u - tc_safe_r();   // слева от кнопки курсора
    L.btn_y = 44 * u;
    L.btn_r = 26 * u;
    L.w = 460 * u;
    L.h = 300 * u;
    L.l = gw / 2 - L.w / 2;
    L.t = gh / 2 - L.h / 2;
    L.out_y = L.t + 78 * u;
    L.out_w = 190 * u;
    L.out_h = 40 * u;
    L.out1_x = gw / 2 - L.out_w / 2 - 8 * u;
    L.out2_x = gw / 2 + L.out_w / 2 + 8 * u;
    L.sl_l = L.l + 40 * u;
    L.sl_r = L.l + L.w - 40 * u;
    L.sl1_y = L.t + 160 * u;
    L.sl2_y = L.t + 222 * u;
    L.ok_x = gw / 2;
    L.ok_y = L.t + L.h - 30 * u;
    L.ok_w = 120 * u;
    L.ok_h = 38 * u;
    return L;
}

function tc_mic_sens_value()
{
    return variable_global_exists("mic_sensitivity") ? global.mic_sensitivity : 0.5;
}

function tc_mic_step(u, gw, gh)
{
    tc_mic_init();
    if (!global.tcmic_recording && !global.tcmic_open)
        return;
    var L = tc_mic_layout(u, gw, gh);
    if (global.tcmic_touch >= 0 && !device_mouse_check_button(global.tcmic_touch, mb_left))
    {
        global.tcmic_touch = -1;
        global.tcmic_slider = -1;
        tc_mic_save();
    }
    for (var i = 0; i < 10; i++)
    {
        if (!device_mouse_check_button_pressed(i, mb_left))
            continue;
        var tx = device_mouse_x_to_gui(i);
        var ty = device_mouse_y_to_gui(i);
        if (!global.tcmic_open)
        {
            if (point_distance(tx, ty, L.btn_x, L.btn_y) < L.btn_r * 1.3)
            {
                global.tcmic_open = true;
                global.tcm_owned[i] = true;
            }
            continue;
        }
        global.tcm_owned[i] = true;
        if (point_in_rectangle(tx, ty, L.ok_x - L.ok_w / 2, L.ok_y - L.ok_h / 2, L.ok_x + L.ok_w / 2, L.ok_y + L.ok_h / 2)
            || point_distance(tx, ty, L.btn_x, L.btn_y) < L.btn_r * 1.3)
        {
            global.tcmic_open = false;
            tc_mic_save();
        }
        else if (abs(ty - L.out_y) < L.out_h / 2 + 4 * u)
        {
            global.tcmic_output = (tx < gw / 2) ? 0 : 1;
            tc_mic_apply();
            tc_mic_save();
        }
        else if (point_in_rectangle(tx, ty, L.l, L.t, L.l + L.w, L.t + L.h))
        {
            global.tcmic_touch = i;
            global.tcmic_slider = (abs(ty - L.sl1_y) < abs(ty - L.sl2_y)) ? 1 : 2;
        }
    }
    if (global.tcmic_touch >= 0)
    {
        global.tcm_owned[global.tcmic_touch] = true;
        var t = clamp((device_mouse_x_to_gui(global.tcmic_touch) - L.sl_l) / (L.sl_r - L.sl_l), 0, 1);
        if (global.tcmic_slider == 1)
            global.tcmic_volume = t;
        else
            global.tcmic_sens = lerp(0.05, 2, t);
        tc_mic_apply();
    }
}

function tc_mic_draw(u, gw, gh)
{
    tc_mic_init();
    if (!global.tcmic_recording && !global.tcmic_open)
        return;
    var L = tc_mic_layout(u, gw, gh);
    var ru_font = tc_mouse_font();
    var ru = ru_font >= 0;
    draw_set_halign(fa_center);
    draw_set_valign(fa_middle);

    // Кнопка: круг со значком микрофона
    draw_set_colour(c_white);
    tcd_disc(L.btn_x, L.btn_y, L.btn_r, global.tcmic_open, c_white, u);
    draw_set_colour(c_white);
    draw_set_alpha(global.tcmic_open ? 1 : 0.8);
    draw_roundrect_ext(L.btn_x - 6 * u, L.btn_y - 14 * u, L.btn_x + 6 * u, L.btn_y + 4 * u, 6 * u, 6 * u, false);
    draw_line_width(L.btn_x, L.btn_y + 6 * u, L.btn_x, L.btn_y + 13 * u, 2 * u);
    draw_line_width(L.btn_x - 7 * u, L.btn_y + 13 * u, L.btn_x + 7 * u, L.btn_y + 13 * u, 2 * u);

    if (!global.tcmic_open)
        return;
    draw_set_colour(c_black);
    draw_set_alpha(0.85);
    draw_roundrect_ext(L.l, L.t, L.l + L.w, L.t + L.h, 16 * u, 16 * u, false);
    draw_set_colour(c_white);
    draw_set_alpha(1);
    draw_roundrect_ext(L.l, L.t, L.l + L.w, L.t + L.h, 16 * u, 16 * u, true);
    draw_set_font(ru ? ru_font : -1);
    draw_text_transformed(gw / 2, L.t + 28 * u, ru ? "Микрофон и звук" : "Microphone & sound", u, u, 0);

    // Вывод звука
    var outs = ru ? ["Основной динамик", "Разговорный"] : ["Loudspeaker", "Earpiece"];
    var ox = [L.out1_x, L.out2_x];
    for (var k = 0; k < 2; k++)
    {
        var sel = global.tcmic_output == k;
        draw_set_alpha(sel ? 0.5 : 0.15);
        draw_roundrect_ext(ox[k] - L.out_w / 2, L.out_y - L.out_h / 2, ox[k] + L.out_w / 2, L.out_y + L.out_h / 2, 10 * u, 10 * u, false);
        draw_set_alpha(1);
        draw_text_transformed(ox[k], L.out_y, outs[k], u * 0.6, u * 0.6, 0);
    }

    // Ползунки
    var names = ru ? ["Громкость игры", "Чувствительность микрофона"] : ["Game volume", "Mic sensitivity"];
    var sens = tc_mic_sens_value();
    var vals = [global.tcmic_volume, (sens - 0.05) / 1.95];
    var shown = [string(round(global.tcmic_volume * 100)) + "%", string_format(sens, 1, 2)];
    var ys = [L.sl1_y, L.sl2_y];
    for (var k = 0; k < 2; k++)
    {
        draw_set_alpha(0.8);
        draw_text_transformed(gw / 2, ys[k] - 22 * u, names[k] + ": " + shown[k], u * 0.65, u * 0.65, 0);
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
