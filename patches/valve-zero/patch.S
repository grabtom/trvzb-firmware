@ Keeps the closed end position true:
@ 1. every move to 0 % drives a few steps past the counted position, so steps
@    lost on the way are recovered at the end stop;
@ 2. the weekly unattended calibration (CA) no longer runs by the clock;
@ 3. writing 3 to the screen direction (datapoint 127) requests one instead;
@ 4. writing 100-150 there sets the margin of point 1 to 0-50 steps. It lives
@    in RAM, so a restart brings the default back.
@ If a calibration fails, stock takes the valve out of service, and only the
@ knob, not a request, brings it back.

    .syntax unified
    .thumb
    .include "stock_symbols.inc"

    @ shortcut: a guess above the 11 steps by which successive calibrations of
    @ the owner's four valves differed; tune it on a real valve. The margin is
    @ not added back on opening, so if it moves the pin instead of stalling at
    @ the end stop, every cycle closes deeper until small openings give no flow.
    .equ DEFAULT_MARGIN_STEPS, 20
    .equ MARGIN_VALUE_BASE, 100
    .equ MAXIMUM_MARGIN_STEPS, 50
    .equ CALIBRATION_REQUEST, 3
    .equ DATAPOINT_VALUE, 4
    .equ CA_SCREEN, 3
    .equ VALVE_IN_SERVICE, 4
    @ Stock's once-a-day latch; without the clock trigger it is free to hold a request.
    .equ REQUEST, CALIBRATION_SCHEDULE_ALREADY_PUSHED
    @ Only the replaced clock trigger used this byte. Holds the written value, 0 = default.
    .equ MARGIN_VALUE, CALIBRATION_SCHEDULE_LAST_DAY


    .section .site.close_call, "ax"
    bl close_with_margin


    .section .site.screen_direction_wake, "ax"
    bl screen_direction_written


@ Replaces stock's weekday and hour tests; r4 = calibration_schedule, r6 = 0,
@ flags = schedule enabled. Stock's temperature and battery tests follow. A
@ refused request is dropped, also while the schedule is disabled: a failed
@ calibration disables it, and the knob that enables it calibrates by itself.
    .section .site.schedule_condition, "ax"
    beq calibration_schedule_task__clear
    ldrb r0, [r4, #REQUEST]
    cmp r0, #0
    beq calibration_schedule_task__clear
    bl valve_state_get
    cmp r0, #VALVE_IN_SERVICE
    bne calibration_schedule_task__clear
    nop


@ Stock jumps here when every test passed; r6 = 0.
    .section .site.schedule_push, "ax"
    strb r6, [r4, #REQUEST]
    movs r0, #CA_SCREEN
    bl screen_push
    b calibration_schedule_task__midnight_check


@ close_with_margin(direction, steps); r4 = valve. A zero-length move stays one.
    .section .site.cave_close, "ax"
    .thumb_func
close_with_margin:
    push {r4, lr}
    ldrb r2, [r4, #VALVE_TARGET_PERCENT]
    cmp r2, #0
    bne close_move
    cmp r1, #0
    beq close_move
    ldr r2, =CALIBRATION_SCHEDULE
    ldrb r2, [r2, #MARGIN_VALUE]
    cmp r2, #0
    bne close_add_margin
    movs r2, #MARGIN_VALUE_BASE + DEFAULT_MARGIN_STEPS
close_add_margin:
    subs r2, r2, #MARGIN_VALUE_BASE
    adds r1, r1, r2
close_move:
    bl motor_move
    pop {r4, pc}
    .ltorg


@ r4 = datapoint frame. Stock has already stored any non-zero value as 2.
    .section .site.cave_request, "ax"
    .thumb_func
screen_direction_written:
    push {r4, lr}
    ldrb r0, [r4, #DATAPOINT_VALUE]
    ldr r1, =CALIBRATION_SCHEDULE
    cmp r0, #CALIBRATION_REQUEST
    bne request_margin
    strb r0, [r1, #REQUEST]
request_margin:
    movs r2, r0
    subs r2, r2, #MARGIN_VALUE_BASE
    cmp r2, #MAXIMUM_MARGIN_STEPS
    bhi request_wake
    strb r0, [r1, #MARGIN_VALUE]
request_wake:
    bl display_wake
    pop {r4, pc}
    .ltorg
