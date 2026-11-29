// стрелки вверх/вниз/влево/вправо, затем Z, X, C
tc_keys = [vk_up, vk_down, vk_left, vk_right, ord("Z"), ord("X"), ord("C")];
tc_names = ["Z", "X", "C"];
tc_held = array_create(7, false);
tc_joy = -1;
tc_jdx = 0;
tc_jdy = 0;
tc_ready = false;
