if (!tc_ready)
    return;

// Переход между главами на iOS: приложение сейчас закроется (см. ios_chapters.gml и arch.mm)
if (variable_global_exists("ios_switching") && global.ios_switching)
{
    var sw_w = display_get_gui_width();
    var sw_h = display_get_gui_height();
    draw_set_alpha(1);
    draw_set_colour(c_black);
    draw_rectangle(0, 0, sw_w, sw_h, false);
    draw_set_colour(c_white);
    draw_set_halign(fa_center);
    draw_set_valign(fa_middle);
    // Латиница: во встроенных шрифтах игры нет кириллицы
    var sw_font = asset_get_index("fnt_main");
    if (sw_font >= 0 && font_exists(sw_font))
        draw_set_font(sw_font);
    var sw_auto = variable_global_exists("tcl_relaunch") && global.tcl_relaunch;
    draw_text_transformed(sw_w / 2, sw_h / 2, sw_auto ? "Restarting iDelta...\nIf it does not reopen, open the app again" : "Restarting iDelta...\nOpen the app again", tc_u * 1.5, tc_u * 1.5, 0);
    draw_set_halign(fa_left);
    draw_set_valign(fa_top);
    return;
}

var old_alpha = draw_get_alpha();
var old_colour = draw_get_colour();
var old_font = draw_get_font();
var old_halign = draw_get_halign();
var old_valign = draw_get_valign();

var u = tc_u;
var active = tc_joy >= 0;
draw_set_circle_precision(48);
draw_set_colour(c_white);

if (!tcl_controls_hidden())
{
    // Стрелки: крестовина или джойстик (вид — touch_style.gml)
    if (tcl_dpad_mode())
        tcd_dpad(tc_jx, tc_jy, tc_jr, tc_held, u);
    else
        tcd_joystick(tc_jx, tc_jy, tc_jr, tc_jdx, tc_jdy, active, tc_held, u);

    // Кнопки (подписи — назначенные клавиши, «Настройки порта» → «Кнопки ›»)
    var fnt = asset_get_index("fnt_main");
    if (fnt >= 0 && font_exists(fnt))
        draw_set_font(fnt);
    for (var b = 0; b < 3; b++)
        tcd_button(tc_bx[b], tc_by[b], tc_brs[b], tc_names[b], tc_held[4 + b], tcd_colour(b), u);

    // Панель над джойстиком: что зажато прямо сейчас
    var ph = 28 * u;
    tcd_panel(tc_jx, tc_jy - tc_jr - 16 * u - ph, tc_jr * 2 + 20 * u, ph, tc_held, tc_names, u);
}
// Подпись авторов в меню выбора глав (флаг ставит патч меню, см. ios_patch.csx)
if (variable_global_exists("idelta_credits") && global.idelta_credits && room == room_first)
{
    var cr_font = tc_mouse_font();
    draw_set_font(cr_font);
    draw_set_colour(c_white);
    draw_set_alpha(0.6);
    draw_set_halign(fa_center);
    draw_set_valign(fa_bottom);
    var cr_text = (cr_font >= 0) ? "Порт от Letoxin с Claude Code" : "Port by Letoxin with Claude Code";
    draw_text_transformed(display_get_gui_width() / 2, display_get_gui_height() - 4 * u, cr_text, u * 0.55, u * 0.55, 0);
}

// Кнопка курсора, тачпад, курсор и настройки — поверх остального управления
tc_mouse_draw(u, display_get_gui_width(), display_get_gui_height());
tc_mic_draw(u, display_get_gui_width(), display_get_gui_height());
tcx_draw(u, display_get_gui_width(), display_get_gui_height());
tcl_draw(u, display_get_gui_width(), display_get_gui_height());

draw_set_alpha(old_alpha);
draw_set_colour(old_colour);
draw_set_font(old_font);
draw_set_halign(old_halign);
draw_set_valign(old_valign);
