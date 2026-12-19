;;; Full map in the pause menu
;;;
;;; Replaces the per-area pause map with the whole map: the same 72 x 72 grid the
;;; end-game map viewer uses (map_tiles.rs, fn write_map_viewer_data). Cells follow
;;; the old pause map rules: explored = palette 2, revealed (map station etc.) =
;;; palette 7, partially revealed = palette 3 (outline), anything else is blank.
;;;
;;; The grid is unpacked into SRAM when the map screen loads. The BG1 tilemap
;;; (64 x 32 at VRAM $3000) holds a window of it, and rows / columns are streamed
;;; in through the NMI VRAM queue as the map scrolls.
;;;
;;; Tilemap row t shows map row t-1 (row 0 is padding, as on the vanilla pause map),
;;; so $B1 / $B3 keep their vanilla meaning and the icon / Samus code only needs
;;; each area's offset on the grid added.

arch snes.cpu
lorom

!pm_code_start = $EAE980
!pm_code_end   = $EB0000

; Data written by map_tiles.rs (fn write_map_viewer_data), must match map_viewer.asm
!vw_record_count = $EACF04
!vw_offset_x     = $EACF06    ; 6 signed words: area origin on the grid, cells
!vw_offset_y     = $EACF12
!vw_map          = $EACF20    ; compressed 72 x 72 words, palette bits = area
!vw_records      = $EAE120    ; item byte, item mask, map offset, tile word

!door_reveal_table = $85A180  ; special_door_reveal.asm

; Zebes Pause Map setting, written by patch.rs (quality of life setting zebes_pause_map):
; 0 = off (one area at a time, as before), 1 = on (A switches between the area view and
; the Zebes view, the full map; the choice is kept in the save file).
!pm_mode      = $EAE9E0
!pm_view      = $7EF5CE       ; 0: one area is shown (old code), 1: the full map

; Saved with the file (saveload.asm saves $7EFE00-$7EFEFF; new_game.asm clears it).
; 0 for a new file: Zebes view, no hints shown yet.
!zp_flags      = $7EFE86
!zp_area_view  = $0001        ; the area view was chosen (A)
!zp_zebes_hint = $0002        ; PRESS A FOR AREA VIEW has been shown
!zp_area_hint  = $0004        ; PRESS A FOR ZEBES VIEW has been shown

; Bottom row hints, pre-rendered in the room name font by patch.rs (write_zebes_map_text):
; $200 bytes of BG3 tiles (VRAM $4600) then a $3C byte BG2 frame row (VRAM $3B01).
!hint_zebes_line = $83C9C0    ; PRESS A FOR AREA VIEW (shown in the Zebes view)
!hint_area_line  = $83CC00    ; PRESS A FOR ZEBES VIEW (shown in the area view)
!pm_hint      = $7EF5AC       ; hint to draw: 0 none, 1 Zebes view hint, 2 area view hint
!pm_hint_on   = $7EF5AE       ; nonzero while a hint is on the bottom row

; Station picked for fast travel in the Zebes view (fast_travel.asm, pmap_point_station)
!pm_station   = $7EF71C       ; 0: none (Samus is shown), else area + 1
!pm_station_x = $7EF71E       ; grid column
!pm_station_y = $7EF720       ; grid row
!pm_glide     = $7EF722       ; nonzero while the view moves to the station
!pm_glide_x   = $7EF724       ; $B1 / $B3 to move to
!pm_glide_y   = $7EF726

; Area colors held (Y or X in the Zebes view): revealed and partially revealed cells
; are drawn in their area's color, e.g. an area left by reloading a save.
!pm_tint      = $7EF728       ; nonzero while shown
!pm_redraw    = $7EF72A       ; window rows still to refill after a change (32 .. 0)
!pm_redraw_t  = $7EF72C       ; window's first row when the change started
!pm_redraw_s  = $7EF72E       ; first row to refill: the screen's top, in that window
!pm_anim_words = $7EF730      ; animated tiles as shown, one word per entry (7)
!pm_area_nib  = $7EE020       ; each cell's area, 4 bits (low nibble = even cell),
                              ; $F = none: 72 * 72 / 2 bytes, ends $7EEA40
!backup_area  = $7E1F62       ; map_area.asm: Samus' area while paused ($1F5B is the area shown)
!label_vram   = $38AA         ; area label in the BG2 tilemap ($8293C3)

; SRAM: free while paused. decompression.asm only uses $703000-$7073FF during
; unpause, and $704000-$7047FF is used by door transitions.
!pm_buf    = $704800          ; 72 x 72 words, ends $707080
!pm_rowbuf = $707080          ; 64 words
!pm_colbuf = $707100          ; 32 words

; WRAM (see rom_map/RAM.txt)
!pm_win_x     = $7EF5B0       ; first map column held in the BG1 tilemap (signed)
!pm_win_t     = $7EF5B2       ; first tilemap row held (signed)
!pm_icon_area = $7EF5B4       ; area of the icon being drawn (map_area.asm)
!pm_save_a1   = $7EF5B6       ; $07A1 / $07A3 while the Samus indicator is drawn
!pm_save_a3   = $7EF5B8
!pm_flag      = $7EF5BA
!pm_tmp       = $7EF5BC
!pm_cam_x     = $7EF5BE       ; last $B1 / $B3 set by this code
!pm_cam_y     = $7EF5C0
!pm_limits    = $7EF5C2       ; copies of $05AC, $05AE, $05B0, $05B2 (4 words)
!pm_seen      = $7EF5CC       ; bit n: area n has been seen (see pm_seen_areas)
!area_seen_mask = $702600     ; map_area.asm: set when Samus enters an area, or for all
                              ; areas from the start if the initial map reveal says so

; Palettes 0 and 1 belong to the HUD (BG3) above the map and the room name below it.
; HDMA channels 4-6 write map versions of them into CGRAM after the HUD, and put
; back the room name colors (palette 0 colors 13-15) before the room name. The NMI
; uploads the whole palette at the start of each frame, so the HUD is never touched.
; Three channels, one color each per line: CGRAM can only be written in H-blank,
; and a fourth channel's write comes too late (it was lost in testing).
!hdma_table      = $7EF600    ; 3 tables, $40 bytes each (see rom_map/RAM.txt)
!hdma_bits       = $70        ; channels 4-6
!hdma_saved      = $7EF5CA    ; = !hdma_saved_mark while the room's channel 4-6 registers are saved
!hdma_saved_mark = $A55A
!hdma_regs       = $7EF5D0    ; the room's $4340-$436F (channels 4-6), 48 bytes
!hdma_start_line = 32         ; first scanline after the HUD (lines 0-31)
!hdma_end_line   = 191        ; last scanline of the map, the room name starts at 192
!hdma_map_line   = 48         ; first scanline of the map (the frame is above it)
; Palette 4 (the frame's, Tourian's in the Zebes view) door colors, from palette 2:
; 6 / 7 (orange / pink) written after the HUD, back for the buttons below the map;
; 14 / 15 (green / gray) only on the map lines, the frame uses them right above and
; below. Beside the map the border (tile $033) uses 14 / 15 too: while the Zebes
; view is shown it is a copy with those pixels in 9 / 8, which get the frame's
; two grays (pm_border_tile).
!border_tile_gfx = $E28660    ; tile $033 in TILE_GFX_ADDR_4BPP (map_tiles.rs)
!border_tile_vram = $0330
!pm_border    = $7EF73E       ; nonzero while the copy is in VRAM
!pm_border_gfx = $7EF740      ; the copy (32 bytes)

;;; Animated map tiles (animated_map_tiles.asm, only applied with that setting): two
;;; items on one tile alternate between their tiles. The table is written by
;;; map_tiles.rs (fn write_double_item_table); +2 is the tile's offset in pm_buf.
!anim_table   = $DFE212       ; 7 entries of 16 bytes, must match animated_map_tiles.asm
!anim_entries = 7
!anim_mask    = $7EF5A0       ; bit n: entry n animates, bit n+8: it is explored
!anim_timer   = $7EF5A2
!anim_state   = $7EF5A4       ; 0: tile a, 2: tile b
!anim_cells   = $7EF700       ; per entry: column, tilemap row (see rom_map/RAM.txt)
!anim_vram    = $DFE282       ; per entry: VRAM address on its own area's map (one area view)
!anim_interval = $001B

!cells    = 72
!blank    = $001F
!vram_map = $3000

; Part of the screen inside the map frame, in cells (x: columns, y: tilemap rows
; relative to the scroll). Scroll limits keep the drawn part of the map inside it.
!view_left   = 2
!view_right  = 30             ; exclusive
!view_top    = 6
!view_bottom = 24             ; exclusive

; Direct page scratch ($00-$29, as the old pause map code used)
!u_out  = $00
!u_len  = $02
!u_cmd  = $04
!u_ref  = $06
!u_tmp  = $08
!u_end  = $0A
!u_ptr  = $0C                 ; 3 bytes
!c_col  = $10                 ; cell column
!c_row  = $12                 ; tilemap row, or map row in pm_classify
!c_cnt  = $14
!c_cnt2 = $16
!c_base = $18
!c_tmp  = $1A
!c_cx   = $1C
!c_cy   = $1E
!b_col0 = $20                 ; bounds of the drawn cells, only while building
!b_col1 = $22
!b_row0 = $24
!b_row1 = $26
!b_found = $28

; Hooks
org $82912C
    jsl pmap_scroll           ; was: JSL $82925D (map scrolling)

org !pm_code_start
; Entry points with fixed addresses, used by other patches:
    jml pmap_build            ; $EAE980: map_progress_maintain.asm ($82943D)
    jml pmap_restore_scroll   ; $EAE984: map_area.asm ($829E27)
    jml pmap_samus_begin      ; $EAE988: map_area.asm, pause_menu_objectives.asm
    jml pmap_samus_end        ; $EAE98C: map_area.asm, pause_menu_objectives.asm
    jml pmap_world_coords     ; $EAE990: map_area.asm
    jml pmap_hdma_on          ; $EAE994: map_area.asm (equipment -> map)
    jml pmap_hdma_off         ; $EAE998: map_area.asm (unpause)
    jml pmap_leave_map        ; $EAE99C: map_area.asm, pause_menu_objectives.asm (map -> equipment / objectives)
    jml pmap_anim_build       ; $EAE9A0: animated_map_tiles.asm (after the map is built)
    jml pmap_anim_tick        ; $EAE9A4: animated_map_tiles.asm (every frame on the map screen)
    jml pmap_area_seen        ; $EAE9A8: map_area.asm (map icons)
    jml pmap_load_tilemap     ; $EAE9AC: map_progress_maintain.asm ($82943D)
    jml pmap_is_full_view     ; $EAE9B0: map_area.asm, carry set if the full map is shown
    jml pmap_pause_start      ; $EAE9B4: (unused: pmap_load_tilemap picks the view while pausing)
    jml pmap_toggle_view      ; $EAE9B8: map_area.asm (switch_map_area): A pressed, switch views
    jml pmap_point_station    ; $EAE9BC: fast_travel.asm: show a map station in the Zebes view
    jml pmap_switch_full      ; $EAE9C0: map_area.asm (switch_map_area): build the full map if it is next
    jml pmap_buttons          ; $EAE9C4: map_area.asm (check_start_select): which switch to do

assert pc() <= !pm_mode
org !pm_mode
    dw $0000                  ; patch.rs writes the mode here

;;; Which view the pause map is in. While pausing (game state Dh), this runs before
;;; map_area.asm's pause_start_hook, so the view is picked here, first.
pmap_load_tilemap:            ; "Load pause menu map tilemap" ($82943D)
    php
    rep #$20
    lda.l $7E0998
    and.w #$00FF
    cmp.w #$000D
    bne .view
    lda.l $7E1F5B             ; (pause_start_hook sets this too, later)
    sta.l !backup_area
    jsl pmap_pause_start
.view:
    lda.l !pm_view
    bne .full
    plp
    jsl $8085C6               ; one area: mirror explored bits, then the old code builds it
    clc
    rtl
.full:
    plp
    jsl pmap_build
    sec
    rtl

pmap_is_full_view:
    php
    rep #$20
    pha
    lda.l !pm_view
    beq .area
    pla
    plp
    sec
    rtl
.area:
    pla
    plp
    clc
    rtl

;;; Map screen buttons (check_start_select). Returns A = 0: nothing, 1: next area,
;;; 2: previous area, 3: switch between the area view and the Zebes view.
;;; In the Zebes view Select / Y / X don't switch areas (Select is fast travel's there).
pmap_buttons:
    php
    rep #$30
    lda.l !pm_mode
    beq .areas
    lda $8F                   ; newly pressed
    bit.w #$0080              ; A
    beq .no_a
    lda.w #$0003
    bra .done
.no_a:
    lda.l !pm_view
    bne .none
.areas:
    lda $8F
    bit.w #$6000              ; Select / Y
    bne .next
    bit.w #$0040              ; X
    bne .prev
.none:
    lda.w #$0000
    bra .done
.next:
    lda.w #$0001
    bra .done
.prev:
    lda.w #$0002
.done:
    plp
    rtl

;;; A pressed (switch_map_area): switch views. Shows Samus' area, as at pause start.
pmap_toggle_view:
    php
    rep #$30
    lda.l !backup_area
    sta.l $7E1F5B
    lda.w #$0000
    sta.l !pm_hint
    sta.l !pm_station
    sta.l !pm_glide
    lda.l !pm_view
    beq .to_zebes
    lda.w #$0000              ; Zebes view -> area view
    sta.l !pm_view
    lda.l !zp_flags
    ora.w #!zp_area_view
    bit.w #!zp_area_hint
    bne .store
    ora.w #!zp_area_hint      ; first time in the area view: PRESS A FOR ZEBES VIEW
    pha
    lda.w #$0002
    sta.l !pm_hint
    pla
    bra .store
.to_zebes:
    lda.w #$0001
    sta.l !pm_view
    lda.l !zp_flags
    and.w #!zp_area_view^$FFFF
.store:
    sta.l !zp_flags
    plp
    rtl

; switch_map_area: if the full map is next, build it ($8293C3 -> pmap_load_tilemap) with
; Samus' area in use, as while it is shown. Carry set if so. A hint on the bottom row
; is taken off first: with room names off nothing else would redraw it.
pmap_switch_full:
    php
    rep #$30
    jsr pm_clear_hint
    lda.l !pm_view
    bne .full
    plp
    clc
    rtl
.full:
    lda.l !backup_area
    sta.l $7E1F5B
    jsl $80858C               ; load explored bits for area
    jsl $8293C3
    plp
    sec
    rtl

;;; Pause start: open on the view chosen last (Zebes Pause Map on), else on the current
;;; area. The first time each view opens, its hint goes on the bottom row.
pmap_pause_start:
    php
    rep #$30
    pha
    lda.w #$0000
    sta.l !pm_hint
    sta.l !pm_hint_on
    sta.l !pm_station
    sta.l !pm_glide
    lda.l !pm_mode
    beq .set                  ; off: one area (A = 0)
    lda.l !zp_flags
    bit.w #!zp_area_view
    bne .area
    bit.w #!zp_zebes_hint
    bne .zebes
    ora.w #!zp_zebes_hint
    sta.l !zp_flags
    lda.w #$0001
    sta.l !pm_hint
.zebes:
    lda.w #$0001
    bra .set
.area:
    bit.w #!zp_area_hint
    bne .area_seen
    ora.w #!zp_area_hint
    sta.l !zp_flags
    lda.w #$0002
    sta.l !pm_hint
.area_seen:
    lda.w #$0000
.set:
    sta.l !pm_view
    pla
    plp
    rtl

;;; Bottom row hint: drawn on the first idle frame of the map screen (pmap_scroll),
;;; over the room name. Same transfers as fast_travel.asm's PRESS B TO WARP.
pm_draw_hint:                 ; A/X/Y 16-bit
    lda.l !pm_hint
    beq .done
    cmp.w #$0001
    beq .zebes
    ldy.w #!hint_area_line
    bra .draw
.zebes:
    ldy.w #!hint_zebes_line
.draw:
    lda.w #$0000
    sta.l !pm_hint
    inc
    sta.l !pm_hint_on
    lda.w #!hint_area_line>>16
    sta !c_tmp
    lda.w #$0200
    sta !c_cnt
    phy
    lda.w #$4600              ; tiles
    jsr pm_queue_vram
    ply
    tya
    clc : adc.w #$0200
    tay
    lda.w #$003C
    sta !c_cnt
    lda.w #$3B01              ; frame row
    jsr pm_queue_vram
    lda.w #pm_text_tilemap>>16
    sta !c_tmp
    lda.w #$0040
    sta !c_cnt
    ldy.w #pm_text_tilemap
    lda.w #$5B00              ; BG3 tilemap row
    jsr pm_queue_vram
    ldy.w #pm_text_tilemap
    lda.w #$5F00              ; 2nd row for rooms with BG3 shift (as map_area.asm)
    jsr pm_queue_vram
.done:
    rts

; Take a hint off the bottom row, leaving it blank (map_area.asm then writes the room
; name if it should be there): the room name's tiles go back (rendered at pause start),
; then the same as map_area.asm does for an area that isn't Samus'.
pm_clear_hint:                ; A/X/Y 16-bit
    lda.l !pm_hint_on
    beq .done
    lda.w #$0000
    sta.l !pm_hint_on
    lda.w #$0070
    sta !c_tmp
    lda.w #$0200
    sta !c_cnt
    ldy.w #$7800              ; room name tiles
    lda.w #$4600
    jsr pm_queue_vram
    lda.w #$003C
    sta !c_cnt
    ldy.w #$7C40              ; frame row fill
    lda.w #$3B01
    jsr pm_queue_vram
    lda.w #$0200
    sta !c_cnt
    ldy.w #$7D00              ; blank name
    lda.w #$5B00
    jsr pm_queue_vram
    ldy.w #$7D00
    lda.w #$5F00
    jsr pm_queue_vram
.done:
    rts

pm_text_tilemap:              ; BG3 tiles C0h..DFh (VRAM $4600), as map_area.asm writes them
    !i = 0
    while !i < 32
        dw $2CC0+!i
        !i #= !i+1
    endwhile

; Queue a VRAM write: A = VRAM address, Y = source, c_tmp = source bank, c_cnt = size
pm_queue_vram:
    pha
    lda.l $7E0330
    tax
    lda !c_cnt
    sta $D0,x
    tya
    sta $D2,x
    lda !c_tmp
    sta $D4,x                 ; (the high byte is overwritten next)
    pla
    sta $D5,x
    txa
    clc : adc.w #$0007
    sta.l $7E0330
    rts

;;; Fast travel (fast_travel.asm): show map station X (an area) in the Zebes view.
;;; A = the station room's position in its area (x low byte, y high byte), or $FFFF
;;; for none. The Samus indicator goes on the station and the view moves to it
;;; (none: back on Samus, and the view moves back to her).
pmap_point_station:
    php
    rep #$30
    cmp.w #$FFFF
    bne .set
    phx
    phy
    lda.w #$0000
    sta.l !pm_station
    jsr pm_samus_cell         ; c_cx, c_cy (tilemap row)
    lda !c_cx
    sta.l !pm_station_x
    lda !c_cy
    dec
    sta.l !pm_station_y
    bra .target
.set:
    phx
    phy
    pha
    txa
    inc
    sta.l !pm_station
    txa
    asl
    tax
    lda $01,s
    and.w #$00FF
    clc : adc.l !vw_offset_x,x
    sta.l !pm_station_x
    pla
    xba
    and.w #$00FF
    clc : adc.l !vw_offset_y,x
    sta.l !pm_station_y

    ; view target: the station in the middle, inside the limits (as pm_camera)
.target:
    lda.l !pm_station_x
    sec : sbc.w #(!view_left+!view_right)/2
    asl #3
    sta !c_tmp
    lda.l !pm_limits          ; min
    sec : sbc.w #$0018
    sta !c_cx
    lda !c_tmp
    sec : sbc !c_cx
    bpl .x_min_ok
    lda !c_cx
    sta !c_tmp
.x_min_ok:
    lda.l !pm_limits+2        ; max
    sec : sbc.w #$00D8
    sta !c_cx
    sec : sbc !c_tmp
    bpl .x_max_ok
    lda !c_cx
    sta !c_tmp
.x_max_ok:
    lda !c_tmp
    sta.l !pm_glide_x

    lda.l !pm_station_y       ; tilemap row = map row + 1
    inc
    sec : sbc.w #(!view_top+!view_bottom)/2
    asl #3
    sta !c_tmp
    lda.l !pm_limits+4
    sec : sbc.w #$0038
    sta !c_cy
    lda !c_tmp
    sec : sbc !c_cy
    bpl .y_min_ok
    lda !c_cy
    sta !c_tmp
.y_min_ok:
    lda.l !pm_limits+6
    sec : sbc.w #$00A9
    sta !c_cy
    sec : sbc !c_tmp
    bpl .y_max_ok
    lda !c_cy
    sta !c_tmp
.y_max_ok:
    lda !c_tmp
    sta.l !pm_glide_y
    lda.w #$0001
    sta.l !pm_glide
    ply
    plx
    plp
    rtl

; Every frame in the Zebes view, before the streaming: move the view 8 pixels a way
; towards the picked station. The d-pad takes over.
pm_glide:
    lda.l !pm_glide
    beq .done
    lda $8B
    and.w #$0F00
    bne .stop
    lda.l !pm_glide_x
    sec : sbc $B1
    beq .x_done
    bmi .left
    lda $B1
    clc : adc.w #$0008
    bra .x_set
.left:
    lda $B1
    sec : sbc.w #$0008
.x_set:
    sta $B1
.x_done:
    lda.l !pm_glide_y
    sec : sbc $B3
    beq .y_done
    bmi .up
    lda $B3
    clc : adc.w #$0008
    bra .y_set
.up:
    lda $B3
    sec : sbc.w #$0008
.y_set:
    sta $B3
.y_done:
    lda $B1
    cmp.l !pm_glide_x
    bne .done
    lda $B3
    cmp.l !pm_glide_y
    bne .done
.stop:
    lda.w #$0000
    sta.l !pm_glide
.done:
    rts

;;; Build the map and its tilemap window. Replaces "Load pause menu map tilemap"
;;; ($82943D), so it runs where the old per-area tilemap was built, and the
;;; vanilla code then DMAs $7E4000 to VRAM $3000.
pmap_build:
    php
    jsl $8085C6               ; mirror the current area's explored bits to $7ECD52
    rep #$30
    phb
    phk : plb                 ; DB = $EA. WRAM is only reached with long addressing here.
    lda.w #$0000              ; area colors: off until Y / X is seen held
    sta.l !pm_tint
    sta.l !pm_redraw
    sta.l !pm_border          ; the border tile as loaded (pm_border_tile copies it)
    jsr pm_seen_areas
    jsr pm_unpack
    jsr pm_records
    jsr pm_classify
    jsr pm_door_reveal
    jsr pm_transitions
    jsr pm_limits
    jsr pm_camera
    jsr pm_fill
    lda.l $7E0998             ; pausing: the gameplay palettes aren't backed up yet ($82:8FD4
    and.w #$00FF              ; runs after this), so the palette swap waits for
    cmp.w #$000D              ; pause_start_hook (pmap_hdma_on)
    beq .no_swap
    jsr pm_hdma_on
.no_swap:
    jsr pm_queue_label
    plb
    plp
    rtl

; The area label is DMA'd straight to VRAM after this runs ($8293C3); queue the full
; map's label to go over it at the next NMI.
pm_queue_label:
    lda.l $7E0330
    tax
    lda.w #$0018
    sta $D0,x
    lda.w #pm_label_full_map
    sta $D2,x
    lda.w #pm_label_full_map>>16
    sta $D4,x
    lda.w #!label_vram
    sta $D5,x
    txa
    clc : adc.w #$0007
    sta.l $7E0330
    rts

pm_label_full_map:            ; ZEBES, same format as the area labels at $82966F
    dw $300F, $300F, $300F, $30D9, $30C4, $30C1, $30C4, $30D2, $300F, $300F, $300F, $300F

;;; Called from "Set up map scrolling for pause menu" ($829E27). The map is
;;; positioned by pmap_build. This puts the scroll and limits back in case
;;; something changed them since.
pmap_restore_scroll:
    php
    rep #$30
    lda.l !pm_cam_x : sta $B1
    lda.l !pm_cam_y : sta $B3
    lda.l !pm_limits   : sta.l $7E05AC
    lda.l !pm_limits+2 : sta.l $7E05AE
    lda.l !pm_limits+4 : sta.l $7E05B0
    lda.l !pm_limits+6 : sta.l $7E05B2
    plp
    rtl

;;; Unpack the grid to SRAM. The game's routine ($80B0FF) can't be used: with
;;; fast decompression on it writes through the WRAM port.
;;; lznint format, the same as rust/lznint.
pm_unpack:                    ; A/X/Y 16-bit, DB = $EA
    ldy.w #!vw_map&$FFFF
    stz !u_out
.next:
    sep #$20
    lda $0000,y
    iny
    cmp.b #$FF
    bne .cmd
    rep #$20
    rts
.cmd:
    sta !u_tmp
    and.b #$E0
    cmp.b #$E0
    bne .short
    lda !u_tmp                ; 111c ccLL LLLLLLLL
    lsr : lsr
    and.b #$07
    sta !u_cmd
    lda !u_tmp
    and.b #$03
    xba
    lda $0000,y
    iny
    rep #$20
    bra .len
.short:
    lda !u_tmp                ; cccL LLLL
    lsr #5
    sta !u_cmd
    lda !u_tmp
    and.b #$1F
    rep #$20
    and.w #$00FF
.len:
    inc
    sta !u_len
    lda !u_cmd
    and.w #$0007
    asl
    tax
    jmp (.table,x)
.table:
    dw .copy, .byte_fill, .word_fill, .increment, .absolute, .absolute, .relative, .relative

.copy:
    tya
    tax                       ; X = source in bank $EA
    lda !u_out
    clc : adc.w #!pm_buf&$FFFF
    tay                       ; Y = destination in bank $70
    lda !u_len
    dec
    mvn !pm_buf>>16, $EA
    phk : plb
    txy                       ; Y = next source byte
    lda !u_out
    clc : adc !u_len
    sta !u_out
    jmp .next

.byte_fill:
    jsr .setup_end
    sep #$20
    lda $0000,y
    iny
-:
    sta.l !pm_buf,x
    inx
    cpx !u_end
    bne -
    jmp .done8

.word_fill:
    jsr .setup_end
    sep #$20
    lda $0000,y : sta !u_tmp
    lda $0001,y : sta !u_tmp+1
    iny : iny
-:
    lda !u_tmp
    sta.l !pm_buf,x
    inx
    cpx !u_end
    bne .word_high
    jmp .done8
.word_high:
    lda !u_tmp+1
    sta.l !pm_buf,x
    inx
    cpx !u_end
    bne -
    bra .done8

.increment:
    jsr .setup_end
    sep #$20
    lda $0000,y
    iny
-:
    sta.l !pm_buf,x
    inc
    inx
    cpx !u_end
    bne -
    bra .done8

.absolute:
    lda $0000,y
    iny : iny
    sta !u_ref
    bra .reference
.relative:
    lda $0000,y
    iny
    and.w #$00FF
    sta !u_tmp
    lda !u_out
    sec : sbc !u_tmp
    sta !u_ref
.reference:
    lda !u_cmd
    lsr                       ; commands 5 and 7 are inverted
    bcs .inverted
    phy
    lda !u_ref
    clc : adc.w #!pm_buf&$FFFF
    tax
    lda !u_out
    clc : adc.w #!pm_buf&$FFFF
    tay
    lda !u_len
    dec
    mvn !pm_buf>>16, !pm_buf>>16   ; copies upwards, so overlapping runs repeat as they should
    phk : plb
    ply
    lda !u_out
    clc : adc !u_len
    sta !u_out
    jmp .next
.inverted:
    jsr .setup_end
    phy
    ldy !u_ref
    lda.w #!pm_buf&$FFFF : sta !u_ptr
    sep #$20
    lda.b #!pm_buf>>16 : sta !u_ptr+2
-:
    lda [!u_ptr],y
    eor.b #$FF
    sta.l !pm_buf,x
    iny
    inx
    cpx !u_end
    bne -
    rep #$20
    ply
    stx !u_out
    jmp .next

.done8:
    rep #$20
    stx !u_out
    jmp .next

.setup_end:                   ; A 16-bit. X = output offset, u_end = offset after this command
    lda !u_out
    tax
    clc : adc !u_len
    sta !u_end
    rts

;;; Draw uncollected items and closed doors (same as viewer_build_map)
pm_records:
    lda.l !vw_record_count
    beq .done
    sta !u_tmp
    ldx.w #$0000
.loop:
    lda.l !vw_records,x
    and.w #$00FF
    tay                       ; Y = byte index in $7ED870
    phx
    tyx
    lda.l $7ED870,x
    plx
    and.l !vw_records+1,x     ; low byte: mask
    and.w #$00FF
    bne .next                 ; collected / opened
    lda.l !vw_records+2,x
    tay
    lda.l !vw_records+4,x
    phx
    tyx
    sta.l !pm_buf,x
    plx
.next:
    txa
    clc : adc.w #$0006
    tax
    dec !u_tmp
    bne .loop
.done:
    rts

;;; Set each cell's palette from its explored / revealed / partially revealed bits,
;;; or blank it. The grid's palette bits hold the area until this runs. Also finds
;;; the bounds of the drawn cells (pm_bounds_add).
pm_classify:
    lda.w #$FFFF              ; no areas yet
    ldx.w #(!cells*!cells/2)-2
.clear_areas:
    sta.l !pm_area_nib,x
    dex : dex
    bpl .clear_areas
    lda.w #$00FF
    sta !b_col0
    sta !b_row0
    stz !b_col1
    stz !b_row1
    stz !b_found
    ldx.w #$0000
    stz !c_row
.row:
    ldy.w #$0000              ; Y = column
.cell:
    lda.l !pm_buf,x
    cmp.w #!blank             ; blank cells are exactly $001F on the grid
    beq .next
    sta !u_tmp
    sty !c_col
    phx
    jsr pm_cell_state         ; A = 0 hidden, 1 partial, 2 revealed, 3 explored
    plx
    cmp.w #$0003 : beq .explored
    cmp.w #$0002 : beq .revealed
    cmp.w #$0001 : beq .partial
    lda.w #!blank
    sta.l !pm_buf,x
    bra .restore
.explored:
    lda !u_tmp
    and.w #$1C00
    xba
    lsr
    tay                       ; Y = area * 2 (Y is put back at .restore)
    lda !u_tmp
    and.w #$E3FF
    ora pm_explored_palette,y
    bra .store
.revealed:
    jsr pm_keep_area
    lda !u_tmp
    ora.w #$1C00              ; palette 7
    bra .store
.partial:
    jsr pm_keep_area
    lda !u_tmp
    and.w #$E3FF
    ora.w #$0C00              ; palette 3
.store:
    sta.l !pm_buf,x
    jsr pm_bounds_add
.restore:
    ldy !c_col
.next:
    inx : inx
    iny
    cpy.w #!cells
    bne .cell
    inc !c_row
    lda !c_row
    cmp.w #!cells
    bne .row
    rts

; Remember the area of the cell at grid offset X (u_tmp: its grid word, palette bits =
; area), for showing area colors. Keeps X and Y.
pm_keep_area:
    phx
    phy
    lda !u_tmp
    and.w #$1C00
    xba
    lsr : lsr                 ; area
    sta !u_end
    txa
    lsr : lsr                 ; byte; carry: odd cell (high nibble)
    tax
    sep #$20
    bcs .high
    lda.l !pm_area_nib,x
    and.b #$F0
    ora !u_end
    bra .store
.high:
    lda !u_end
    asl #4
    sta !u_end
    lda.l !pm_area_nib,x
    and.b #$0F
    ora !u_end
.store:
    sta.l !pm_area_nib,x
    rep #$20
    ply
    plx
    rts

; A = grid word of the cell at grid offset X. Out: A as shown: while area colors are
; held, revealed / partially revealed cells get their area's explored palette. Uses X.
pm_tint_word:
    pha
    lda.l !pm_tint
    beq .as_is
    lda $01,s
    and.w #$1C00
    cmp.w #$1C00              ; revealed
    beq .area
    cmp.w #$0C00              ; partially revealed
    bne .as_is
.area:
    txa
    lsr : lsr                 ; byte; carry: odd cell (high nibble)
    tax
    lda.l !pm_area_nib,x
    bcc .low
    lsr #4
.low:
    and.w #$000F
    cmp.w #$000F
    beq .as_is                ; not a cell with an area (e.g. a transition marker)
    asl
    tax
    pla
    and.w #$E3FF
    ora.l pm_explored_palette,x
    rts
.as_is:
    pla
    rts

; Every frame in the Zebes view: Y or X held shows area colors. On a change the
; window is refilled one row a frame, from the top of the screen down (and round),
; and the row uploaded: all of it at once takes about five frames, a lag frame skips
; the palette upload and the HUD shows the map's colors. Rows that scroll in
; meanwhile come colored already (pm_cell), so only rows of the window as it was
; are refilled.
pm_tint_check:                ; A/X/Y 16-bit, DB = $EA
    lda $8B
    and.w #$4040              ; Y / X
    beq .set
    lda.w #$0001
.set:
    cmp.l !pm_tint
    beq .refill
    sta.l !pm_tint
    lda.l !pm_win_t
    sta.l !pm_redraw_t
    lda $B3                   ; screen's top tilemap row, as a row of the window
    lsr #3
    sec : sbc.l !pm_win_t
    sta.l !pm_redraw_s
    lda.w #$0020
    sta.l !pm_redraw
.refill:
    lda.l !pm_redraw
    bne .rows
    rts
.rows:
    dec
    sta.l !pm_redraw
    eor.w #$001F              ; k = 0-31
    clc : adc.l !pm_redraw_s
    and.w #$001F
    clc : adc.l !pm_redraw_t
    sta !c_row
    lda.w #$0001
    sta !c_cnt2
.row:
    lda !c_row                ; still in the window?
    sec : sbc.l !pm_win_t
    cmp.w #$0020
    bcs .next
    jsr pm_fill_line
    lda !c_row                ; upload it: 64 bytes from each page
    and.w #$001F
    asl #6
    pha
    clc : adc.w #$4000
    tay
    lda.w #$007E
    sta !c_tmp
    lda.w #$0040
    sta !c_cnt
    lda $01,s
    lsr
    clc : adc.w #!vram_map
    jsr pm_queue_vram
    pla
    pha
    clc : adc.w #$4800
    tay
    pla
    lsr
    clc : adc.w #!vram_map+$400
    jsr pm_queue_vram
.next:
    inc !c_row
    dec !c_cnt2
    bne .row
    rts

; Add cell c_col, c_row (map row) to the bounds of the drawn cells. Keeps X and Y.
pm_bounds_add:
    inc !b_found
    lda !c_col
    cmp !b_col0 : bcs .col0_ok
    sta !b_col0
.col0_ok:
    cmp !b_col1 : bcc .col1_ok
    sta !b_col1
.col1_ok:
    lda !c_row
    cmp !b_row0 : bcs .row0_ok
    sta !b_row0
.row0_ok:
    cmp !b_row1 : bcc .row1_ok
    sta !b_row1
.row1_ok:
    rts

; In: c_col, c_row (map row), u_tmp = grid word. Out: A = state. Uses X, Y, u_ref, u_end, u_cmd.
; Bit layout matches viewer_is_explored and xy_to_explored_bit_ptr in patch.rs.
pm_cell_state:
    lda !u_tmp
    and.w #$1C00
    xba
    lsr
    tax                       ; X = area * 2
    cpx.w #$000C
    bcs .hidden
    stx !u_cmd
    lda !c_row
    sec : sbc.l !vw_offset_y,x    ; local row
    cmp.w #$001F
    bcs .hidden               ; rows 0-30
    inc
    asl #5
    sta !u_ref                ; (local row + 1) * 32
    lda !c_col
    sec : sbc.l !vw_offset_x,x    ; local column
    cmp.w #$0040
    bcs .hidden
    cmp.w #$0020
    bcc .page0
    clc : adc.w #$03E0        ; second page: + 32*32 - 32
.page0:
    clc : adc !u_ref          ; bit index within the area
    pha
    and.w #$0007
    tay
    lda pm_bit_masks,y
    and.w #$00FF
    sta !u_ref                ; mask
    pla
    lsr #3
    sta !u_end                ; byte within the area
    lda !u_cmd
    xba
    lsr                       ; area * $100
    clc : adc !u_end
    tax
    lda.l $7ECD52,x
    and !u_ref
    bne .explored
    phx                       ; revealed tiles only show in areas that have been seen
    ldx !u_cmd
    lda.l !pm_seen
    and pm_area_bits,x
    plx
    and.w #$00FF
    beq .hidden
    lda.l $702000,x
    and !u_ref
    bne .revealed
    lda.l $702700,x
    and !u_ref
    bne .partial
.hidden:
    lda.w #$0000
    rts
.partial:
    lda.w #$0001
    rts
.revealed:
    lda.w #$0002
    rts
.explored:
    lda.w #$0003
    rts

pm_bit_masks:
    db $80, $40, $20, $10, $08, $04, $02, $01

;;; special_door_reveal.asm for the whole map: a door next to a partially revealed
;;; tile is shown on the neighbouring tile. The table holds area-local tilemap
;;; addresses in $7E4000, which are turned into grid cells here.
;;; Area transition markers (letters / arrows, as the customize setting): where a door
;;; leads into another area, that area's map has a marker in the cell outside the door.
;;; On the full map the cell belongs to the other area's room, so the marker is drawn only
;;; while the cell is still blank, and only when the area view would show it (the marker's
;;; own area: explored, or revealed / partially revealed once that area has been seen).
;;; Palette 7 as on the area map: the swap leaves its colors (the area colors) alone.
!trans_table = $83CE40        ; count, then 8 bytes each: grid byte offset, column, row
                              ; (bytes), area * $400, tile word (map_tiles.rs)
pm_transitions:               ; A/X/Y 16-bit, DB = $EA
    lda.l !trans_table
    beq .done
    sta !c_cnt
    ldx.w #$0002
.loop:
    stx !c_cnt2
    lda.l !trans_table,x      ; grid offset
    tax
    lda.l !pm_buf,x
    cmp.w #!blank
    bne .next                 ; the other area's room is shown there
    ldx !c_cnt2
    lda.l !trans_table+2,x
    and.w #$00FF
    sta !c_col
    lda.l !trans_table+3,x
    and.w #$00FF
    sta !c_row
    lda.l !trans_table+4,x
    sta !u_tmp
    jsr pm_cell_state
    cmp.w #$0000
    beq .next
    ldx !c_cnt2
    lda.l !trans_table+6,x
    pha
    lda.l !trans_table,x
    tax
    pla
    sta.l !pm_buf,x
    jsr pm_bounds_add
.next:
    lda !c_cnt2
    clc : adc.w #$0008
    tax
    dec !c_cnt
    bne .loop
.done:
    rts

pm_door_reveal:
    ldx.w #$0000
.loop:
    stx !u_out
    lda.l !door_reveal_table,x
    cmp.w #$FFFF
    bne .record
    rts
.record:
    cmp.w #$0006
    bcc .area_ok
    jmp .skip
.area_ok:
    asl
    sta !u_cmd                ; area * 2
    tax
    lda.l !pm_seen
    and pm_area_bits,x
    ldx !u_out
    and.w #$00FF
    bne .seen
    jmp .skip                 ; area not seen yet
.seen:
    lda.l !door_reveal_table+4,x
    sta !u_tmp
    lda.l !door_reveal_table+2,x
    tax
    lda.l $700000,x
    and !u_tmp
    beq .skip                 ; triggering tile not partially revealed
    ldx !u_out
    lda.l !door_reveal_table+8,x
    sta !u_tmp
    lda.l !door_reveal_table+6,x
    tax
    lda.l $700000,x
    and !u_tmp
    bne .skip                 ; target tile already partially revealed
    ldx !u_out
    lda.l !door_reveal_table+10,x
    sec : sbc.w #$4000
    sta !u_tmp                ; byte offset in the area tilemap
    and.w #$003E
    lsr
    sta !c_col
    lda !u_tmp
    and.w #$0800
    beq .page0
    lda !c_col
    clc : adc.w #$0020
    sta !c_col
.page0:
    lda !u_tmp
    and.w #$07C0
    lsr #6
    dec
    sta !c_row                ; local map row (tilemap row - 1)
    ldx !u_cmd
    lda !c_col
    clc : adc.l !vw_offset_x,x
    sta !c_col
    cmp.w #!cells
    bcs .skip
    lda !c_row
    clc : adc.l !vw_offset_y,x
    cmp.w #!cells
    bcs .skip
    sta !c_row
    jsr pm_index              ; A = row, c_col = column
    tay
    ldx !u_out
    lda.l !door_reveal_table+12,x
    tyx
    sta.l !pm_buf,x
    jsr pm_bounds_add
.skip:
    lda !u_out
    clc : adc.w #$000E
    tax
    jmp .loop

; In: A = map row, c_col = column. Out: A = byte offset in pm_buf. Uses c_tmp.
pm_index:
    asl #3
    sta !c_tmp
    asl #3
    clc : adc !c_tmp          ; row * 72
    clc : adc !c_col
    asl
    rts

;;; Scroll limits from the bounds of the drawn cells (pm_classify, pm_door_reveal).
;;; Kept in u_out..u_ref as cells (min x, max x, min y, max y) for pm_camera.
pm_limits:
    lda !b_col0 : sta !u_out  ; first column
    lda !b_col1 : sta !u_len  ; last column
    lda !b_row0 : sta !u_cmd  ; first row
    lda !b_row1 : sta !u_ref  ; last row
    jsr pm_samus_cell         ; c_cx = column, c_cy = tilemap row
    lda !b_found
    bne .found
    lda !c_cx                 ; nothing drawn: use Samus' cell
    sta !u_out
    sta !u_len
    lda !c_cy
    dec
    sta !u_cmd
    sta !u_ref
.found:
    ; x: columns u_out .. u_len
    lda !u_out
    sec : sbc.w #!view_left
    sta !u_tmp                ; min
    lda !u_len
    inc
    sec : sbc.w #!view_right
    sta !u_end                ; max
    sec : sbc !u_tmp
    bpl .x_ok
    lda !u_out                ; narrower than the view: centre it
    clc : adc !u_len
    inc
    lsr
    sec : sbc.w #(!view_left+!view_right)/2
    sta !u_tmp
    sta !u_end
.x_ok:
    lda !u_tmp : sta !u_out
    lda !u_end : sta !u_len
    ; y: tilemap rows u_cmd+1 .. u_ref+1
    lda !u_cmd
    inc
    sec : sbc.w #!view_top
    sta !u_tmp                ; min
    lda !u_ref
    inc : inc
    sec : sbc.w #!view_bottom
    sta !u_end                ; max
    sec : sbc !u_tmp
    bpl .y_ok
    lda !u_cmd
    clc : adc !u_ref
    clc : adc.w #$0003        ; (first + 1) + (last + 1) + 1
    lsr
    sec : sbc.w #(!view_top+!view_bottom)/2
    sta !u_tmp
    sta !u_end
.y_ok:
    lda !u_tmp : sta !u_cmd
    lda !u_end : sta !u_ref

    ; Map scroll arrows ($82B934) show while the scroll is inside these:
    ; left:  $05AC - $18 < $B1
    ; right: $05AE + $20 - $100 >= $B1 ($20: map_area.asm patches $82B955)
    ; up:    $05B0 - $38 < $B3
    ; down:  $05B2 - $B1 >= $B3
    lda !u_out : asl #3
    clc : adc.w #$0018
    sta.l $7E05AC
    sta.l !pm_limits
    lda !u_len : asl #3
    clc : adc.w #$00D8        ; max - 8 + $E0
    sta.l $7E05AE
    sta.l !pm_limits+2
    lda !u_cmd : asl #3
    clc : adc.w #$0038
    sta.l $7E05B0
    sta.l !pm_limits+4
    lda !u_ref : asl #3
    clc : adc.w #$00A9        ; max - 8 + $B1
    sta.l $7E05B2
    sta.l !pm_limits+6
    rts

; Out: c_cx = Samus' grid column, c_cy = her tilemap row. Same sum as $82B9C8.
pm_samus_cell:
    lda.l !backup_area
    and.w #$00FF
    asl
    tax
    lda.l $7E0AF6
    xba
    and.w #$00FF
    clc : adc.l $7E07A1
    clc : adc.l !vw_offset_x,x
    sta !c_cx
    lda.l $7E0AFA
    xba
    and.w #$00FF
    clc : adc.l $7E07A3
    inc
    clc : adc.l !vw_offset_y,x
    sta !c_cy
    rts

;;; Start with Samus in the middle of the view, inside the limits.
pm_camera:
    lda !c_cx
    sec : sbc.w #(!view_left+!view_right)/2
    sta !c_cx
    sec : sbc !u_out
    bpl .x_min_ok
    lda !u_out : sta !c_cx
.x_min_ok:
    lda !u_len
    sec : sbc !c_cx
    bpl .x_max_ok
    lda !u_len : sta !c_cx
.x_max_ok:
    lda !c_cy
    sec : sbc.w #(!view_top+!view_bottom)/2
    sta !c_cy
    sec : sbc !u_cmd
    bpl .y_min_ok
    lda !u_cmd : sta !c_cy
.y_min_ok:
    lda !u_ref
    sec : sbc !c_cy
    bpl .y_max_ok
    lda !u_ref : sta !c_cy
.y_max_ok:
    lda !c_cx
    asl #3
    sta $B1
    sta.l !pm_cam_x
    lda !c_cy
    asl #3
    sta $B3
    sta.l !pm_cam_y
    lda !c_cx
    sec : sbc.w #15           ; window columns c_cx-15 .. c_cx+48
    sta.l !pm_win_x
    lda !c_cy
    dec                       ; window rows c_cy-1 .. c_cy+30
    sta.l !pm_win_t
    rts

;;; Fill the tilemap buffer at $7E4000 (64 x 32, two 32 x 32 pages) with the window.
pm_fill:
    lda.l !pm_win_t
    sta !c_row
    lda.w #$0020
    sta !c_cnt2
.row:
    jsr pm_fill_line
    inc !c_row
    dec !c_cnt2
    bne .row
    rts

;;; Fill window row c_row (a tilemap row) into the tilemap buffer, all 64 columns.
;;; Keeps c_row, c_cnt2.
pm_fill_line:
    lda !c_row
    and.w #$001F
    asl #6
    sta !c_base               ; row offset in a page
    lda.l !pm_win_x
    sta !c_col
    lda.w #$0040
    sta !c_cnt
    lda !c_row                ; source offset of this row, or negative if off the map
    dec
    cmp.w #!cells
    bcc .row_on_map
    lda.w #$FFFF
    bra .row_base
.row_on_map:
    asl #3
    sta !c_tmp
    asl #3
    clc : adc !c_tmp
    asl                       ; row * 144
.row_base:
    sta !u_ref
.col:
    lda !u_ref
    bmi .blank
    lda !c_col
    cmp.w #!cells
    bcs .blank                ; also catches negative columns
    asl
    clc : adc !u_ref
    tax
    lda.l !pm_buf,x
    jsr pm_tint_word
    bra .put
.blank:
    lda.w #!blank
.put:
    tay
    lda !c_col
    and.w #$003F
    cmp.w #$0020
    bcc .page0
    and.w #$001F
    asl
    clc : adc.w #$0800
    bra .addr
.page0:
    asl
.addr:
    clc : adc !c_base
    tax
    tya
    sta.l $7E4000,x
    inc !c_col
    dec !c_cnt
    bne .col
    rts

; In: c_col (signed), c_row = tilemap row (signed). Out: A = tilemap word. Uses X, c_tmp.
pm_cell:
    lda !c_col
    cmp.w #!cells
    bcs .blank                ; also catches negative columns
    lda !c_row
    dec
    cmp.w #!cells
    bcs .blank
    asl #3
    sta !c_tmp
    asl #3
    clc : adc !c_tmp          ; row * 72
    clc : adc !c_col
    asl
    tax
    lda.l !pm_buf,x
    jmp pm_tint_word
.blank:
    lda.w #!blank
    rts

;;; Every frame on the map screen: the existing scrolling ($82925D, fast_pause_menu.asm),
;;; then load a new column / row into the tilemap when the view reaches the edge of
;;; the window. Scrolling moves 8 pixels at most, so one of each is enough.
pmap_scroll:
    jsl $82925D
    php
    rep #$30
    phb
    phk : plb
    jsr pm_draw_hint
    lda.l !pm_view
    bne .full_view
    plb
    plp                       ; one area: as before
    rtl
.full_view:
    jsr pm_glide
    jsr pm_tint_check
    lda $B1
    sta.l !pm_cam_x
    jsr pm_asr3
    sta !c_cx
    lda $B3
    sta.l !pm_cam_y
    jsr pm_asr3
    sta !c_cy

    lda !c_cx                 ; columns c_cx .. c_cx+32 are on screen
    sec : sbc.l !pm_win_x
    bpl .not_left
    lda.l !pm_win_x
    dec
    sta.l !pm_win_x
    sta !c_col
    jsr pm_stream_col
    bra .rows
.not_left:
    cmp.w #$0020
    bmi .rows
    lda.l !pm_win_x
    clc : adc.w #$0040
    sta !c_col
    jsr pm_stream_col
    lda.l !pm_win_x
    inc
    sta.l !pm_win_x

.rows:                        ; tilemap rows c_cy .. c_cy+28 are on screen
    lda !c_cy
    sec : sbc.l !pm_win_t
    bpl .not_up
    lda.l !pm_win_t
    dec
    sta.l !pm_win_t
    sta !c_row
    jsr pm_stream_row
    bra .done
.not_up:
    cmp.w #$0004
    bmi .done
    lda.l !pm_win_t
    clc : adc.w #$0020
    sta !c_row
    jsr pm_stream_row
    lda.l !pm_win_t
    inc
    sta.l !pm_win_t
.done:
    jsr pm_hdma_on
    plb
    plp
    rtl

pm_asr3:                      ; A = A >> 3, signed
    cmp.w #$8000 : ror
    cmp.w #$8000 : ror
    cmp.w #$8000 : ror
    rts

; Column c_col, window rows. Uses c_row, c_cnt.
pm_stream_col:
    lda.l !pm_win_t
    sta !c_row
    lda.w #$0020
    sta !c_cnt
.loop:
    jsr pm_cell
    pha
    lda !c_row
    and.w #$001F
    asl
    tax
    pla
    sta.l !pm_colbuf,x
    inc !c_row
    dec !c_cnt
    bne .loop
    lda !c_col
    and.w #$003F
    cmp.w #$0020
    bcc .page0
    and.w #$001F
    ora.w #$0400
.page0:
    clc : adc.w #!vram_map|$8000  ; bit 15: VRAM step 32 words
    ldy.w #!pm_colbuf&$FFFF
    jmp pm_queue

; Tilemap row c_row, window columns. Uses c_col, c_cnt.
pm_stream_row:
    lda.l !pm_win_x
    sta !c_col
    lda.w #$0040
    sta !c_cnt
.loop:
    jsr pm_cell
    pha
    lda !c_col
    and.w #$003F
    asl
    tax
    pla
    sta.l !pm_rowbuf,x
    inc !c_col
    dec !c_cnt
    bne .loop
    lda !c_row
    and.w #$001F
    asl #5
    clc : adc.w #!vram_map
    sta !c_tmp
    ldy.w #!pm_rowbuf&$FFFF
    jsr pm_queue              ; columns 0-31
    lda !c_tmp
    clc : adc.w #$0400
    ldy.w #(!pm_rowbuf+$40)&$FFFF
    ; columns 32-63, falls through

; Queue 64 bytes from bank $70 (Y) to VRAM (A) in the NMI's VRAM write table
pm_queue:
    pha
    lda.l $7E0330
    tax
    lda.w #$0040
    sta $D0,x                 ; size
    tya
    sta $D2,x                 ; source
    lda.w #!pm_buf>>16
    sta $D4,x                 ; bank (the high byte is overwritten next)
    pla
    sta $D5,x                 ; VRAM address
    txa
    clc : adc.w #$0007
    sta.l $7E0330
    rts

;;; Samus indicator: $82B9C8 works from $07A1 / $07A3 (room position in the area).
;;; Move them onto the grid while it runs. Carry set if the indicator is inside the
;;; map frame, so it should be drawn. pmap_samus_end puts them back.
pmap_samus_begin:
    php
    rep #$30
    phx
    phy
    lda.l $7E07A1 : sta.l !pm_save_a1
    lda.l $7E07A3 : sta.l !pm_save_a3
    lda.l !pm_view
    bne .full_view
    lda.l $7E1F5B             ; one area: only on Samus' own area, positions unchanged
    cmp.l !backup_area
    beq .position
    jmp .hidden
.full_view:
    lda.l !pm_station
    bne .station
    lda.l !backup_area
    and.w #$00FF
    asl
    tax
    lda.l !pm_save_a1
    clc : adc.l !vw_offset_x,x
    sta.l $7E07A1
    lda.l !pm_save_a3
    clc : adc.l !vw_offset_y,x
    sta.l $7E07A3
    bra .position
.station:                     ; fast travel: on the picked station instead
    lda.l $7E0AF6             ; (less Samus' screen in her room, which $82B9C8 adds)
    xba
    and.w #$00FF
    sta.l !pm_tmp
    lda.l !pm_station_x
    sec : sbc.l !pm_tmp
    sta.l $7E07A1
    lda.l $7E0AFA
    xba
    and.w #$00FF
    sta.l !pm_tmp
    lda.l !pm_station_y
    sec : sbc.l !pm_tmp
    sta.l $7E07A3
.position:
    lda.l $7E0AF6             ; screen position, as $82B9C8 works it out
    xba
    and.w #$00FF
    clc : adc.l $7E07A1
    asl #3
    sec : sbc $B1
    cmp.w #$0100
    bcs .hidden
    lda.l $7E0AFA
    xba
    and.w #$00FF
    clc : adc.l $7E07A3
    inc
    asl #3
    sec : sbc $B3
    cmp.w #$0020
    bcc .hidden
    cmp.w #$00C0
    bcs .hidden
    lda.w #$0001
    bra .store
.hidden:
    lda.w #$0000
.store:
    sta.l !pm_flag
    ply
    plx
    plp
    lda.l !pm_flag
    lsr                       ; carry = drawn
    rtl

pmap_samus_end:
    php
    rep #$20
    lda.l !pm_save_a1 : sta.l $7E07A1
    lda.l !pm_save_a3 : sta.l $7E07A3
    plp
    rtl

;;; Map icons: A = area-local coordinates (x low byte, y high byte) of an icon in
;;; area !pm_icon_area. Returns them on the grid, which fits in a byte each way.
pmap_world_coords:
    php
    rep #$30
    pha
    lda.l !pm_view
    bne .full_view
    pla                       ; one area: coordinates stay as they are
    plp
    rtl
.full_view:
    pla
    phx
    pha
    lda.l !pm_icon_area
    and.w #$00FF
    asl
    tax
    lda $01,s
    and.w #$00FF
    clc : adc.l !vw_offset_x,x
    and.w #$00FF
    sta.l !pm_tmp
    lda $01,s
    xba
    and.w #$00FF
    clc : adc.l !vw_offset_y,x
    xba
    and.w #$FF00
    ora.l !pm_tmp
    sta $01,s
    pla
    plx
    plp
    rtl

;;; Area palettes. Explored cells of each area use the palette in pm_explored_palette.
;;; Palettes 0 and 1 are written by HDMA below the HUD; 2, 5 and 6 are written to the
;;; palette buffer while the map screen is shown (5 and 6 are put back for the
;;; equipment / objectives screens). 3 = partially revealed, 7 = revealed.
;;; 4 is the frame's, which doesn't use colors 1, 2, 3 and 5: Tourian gets those
;;; (put back as 5 and 6 are). Its colors 12 / 15 (item dot / gray door) stay the
;;; frame's (dark gray / gray instead of black / gray-pink): close enough.
;;;                 Crateria Brinstar Norfair  W.Ship   Maridia  Tourian
pm_explored_palette:
    dw              $0800,   $0000,   $0400,   $1400,   $1800,   $1000
pm_palette_area:              ; area * 2 shown by palettes 0 and 1 (HDMA)
    dw $0002, $0004
pm_buffer_palettes:           ; palette buffer offset, area * 2: palettes 2, 5, 6
    dw $0040, $0000
    dw $00A0, $0006
    dw $00C0, $0008

; must match area_palettes_explored(_light) in map_area.asm
pm_area_dark:
    dw $6C12, $0240, $0017, $0230, $7583, $0195
pm_area_light:
    dw $7DFB, $332C, $319F, $2EF7, $7E8C, $323D

; CGRAM index written by each slot: slot = line * 3 + channel. Index 16
; (palette 1 color 0) is never shown, so it takes the spare slots.
; Colors 8-11 are not swapped: the full map doesn't use them (they were the area
; transition arrows), and BG3 fills the screen behind the map with color 11 of
; palette 0, which has to stay black.
;;; Once per Zebes view: the border tile copy, with its pixels in colors 15 / 14 moved to
;;; 8 / 9 (planes: where 1, 2, 3 are set, flip 0 and clear 1, 2), so 14 / 15 are free
;;; beside the map. pmap_leave_map puts the tile back.
pm_border_tile:               ; A/X/Y 16-bit
    lda.l !pm_border
    bne .done
    ldx.w #$001E
.copy:
    lda.l !border_tile_gfx,x
    sta.l !pm_border_gfx,x
    dex : dex
    bpl .copy
    sep #$20
    ldx.w #$000E              ; row * 2
.row:
    lda.l !pm_border_gfx+1,x  ; plane 1
    and.l !pm_border_gfx+16,x ; plane 2
    and.l !pm_border_gfx+17,x ; plane 3
    sta !u_end                ; pixels in 14 / 15
    lda.l !pm_border_gfx,x
    eor !u_end
    sta.l !pm_border_gfx,x
    lda !u_end
    eor.b #$FF
    pha
    and.l !pm_border_gfx+1,x
    sta.l !pm_border_gfx+1,x
    pla
    and.l !pm_border_gfx+16,x
    sta.l !pm_border_gfx+16,x
    dex : dex
    bpl .row
    rep #$20
    lda.w #!pm_border_gfx>>16
    sta !c_tmp
    lda.w #$0020
    sta !c_cnt
    ldy.w #!pm_border_gfx
    lda.w #!border_tile_vram
    jsr pm_queue_vram
    lda.w #$0001
    sta.l !pm_border
.done:
    rts

pm_tourian_colors:            ; palette 4 colors (* 2) for Tourian, free in the frame
    dw 2, 4, 6, 10

pm_hdma_slots:
    db 1, 2, 3, 4, 5, 6, 7, 12, 13, 14, 15
    db 17, 18, 19, 20, 21, 22, 23, 28, 29, 30, 31
    db 70, 71                 ; palette 4 colors 6 / 7: Tourian's orange / pink doors

;;; Long entry points
pmap_hdma_on:
    php
    rep #$30
    lda.l !pm_view
    bne .full_view
    plp                       ; one area: palettes as before, no HDMA
    rtl
.full_view:
    phb
    phk : plb
    jsr pm_hdma_on
    plb
    plp
    rtl

; Stop the swap and give channels 4-6 back to the room (e.g. the Landing Site sky):
; room HDMA objects set their channel registers when they start, not every frame.
pmap_hdma_off:
    php
    sep #$20
    lda $85
    and.b #!hdma_bits^$FF
    sta $85
    rep #$30
    lda.l !hdma_saved
    cmp.w #!hdma_saved_mark
    bne .done
    phx
    ldx.w #$002E
.copy:
    lda.l !hdma_regs,x
    sta.l $004340,x
    dex : dex
    bpl .copy
    plx
    lda.w #$0000
    sta.l !hdma_saved
.done:
    plp
    rtl

; Leaving the map screen for the equipment / objectives screen: stop the HDMA and put
; palettes 5 and 6 back as the pause menu loaded them.
pmap_leave_map:
    php
    rep #$20
    lda.l !pm_view
    bne .full_view
    plp                       ; one area: nothing of ours to undo
    rtl
.full_view:
    plp
    jsl pmap_hdma_off
    php
    rep #$30
    phx
    phy
    ldx.w #$003E
.copy:
    lda.l $B6F0A0,x
    sta.l $7EC0A0,x
    dex : dex
    bpl .copy
    ldx.w #$0012              ; palette 4 colors 1-9 (Tourian's, the border's grays)
.copy_4:
    lda.l $B6F080,x
    sta.l $7EC080,x
    dex : dex
    bne .copy_4
    lda.l !pm_border          ; the border tile back
    beq .tile_ok
    lda.w #$0000
    sta.l !pm_border
    lda.w #!border_tile_gfx>>16
    sta !c_tmp
    lda.w #$0020
    sta !c_cnt
    ldy.w #!border_tile_gfx
    lda.w #!border_tile_vram
    jsr pm_queue_vram
.tile_ok:
    ply
    plx
    plp
    rtl

; Build the tables, point channels 4-7 at them and turn them on. Run every frame on
; the map screen, so the tables follow palette 2 if something changes it.
pm_hdma_on:                   ; A/X/Y 16-bit, DB = $EA
    jsr pm_buffer_palettes_on
    jsr pm_hdma_build
    lda.l !hdma_saved         ; first time since the swap was off: keep the room's registers
    cmp.w #!hdma_saved_mark
    beq .saved
    ldx.w #$002E
.save:
    lda.l $004340,x
    sta.l !hdma_regs,x
    dex : dex
    bpl .save
    lda.w #!hdma_saved_mark
    sta.l !hdma_saved
.saved:
    ldx.w #$0000              ; channel registers offset ($40, $50, $60, $70)
    ldy.w #!hdma_table&$FFFF
.channel:
    lda.w #$2103              ; mode 3 (write twice, twice), B address $21 ($2121, $2122)
    sta.l $004340,x
    tya
    sta.l $004342,x
    sep #$20
    lda.b #!hdma_table>>16
    sta.l $004344,x
    rep #$20
    tya
    clc : adc.w #$0040
    tay
    txa
    clc : adc.w #$0010
    tax
    cpx.w #$0030
    bne .channel
    sep #$20
    lda $85
    ora.b #!hdma_bits
    sta $85                   ; the NMI writes this to $420C
    rep #$20
    rts

; Each table: a write to the hidden color 16 at line 0, eight lines of map colors
; after the HUD (three per line, one per channel), then the room name colors again
; on the map's last line.
pm_hdma_build:                ; A/X/Y 16-bit, DB = $EA
    stz !u_tmp                ; channel
.channel:
    lda !u_tmp
    xba
    lsr : lsr
    tax                       ; X = channel * $40
    lda.w #!hdma_start_line
    jsr .byte
    jsr .dummy
    lda.w #$0088              ; repeat: one write on each of the next 8 lines
    jsr .byte
    stz !u_len                ; line
.line:
    lda !u_len
    asl
    clc : adc !u_len
    clc : adc !u_tmp
    tay                       ; slot = line * 3 + channel
    lda pm_hdma_slots,y
    and.w #$00FF
    pha
    jsr .byte
    lda $01,s
    jsr .byte
    pla
    jsr pm_map_color
    jsr .word
    inc !u_len
    lda !u_len
    cmp.w #$0008
    bne .line
    lda !u_tmp
    cmp.w #$0002
    beq .third
    ; channels 0 / 1: palette 4 color 14 / 15 for the map lines only (at most 127
    ; lines per entry), then the room name color, then the frame's color again
    lda.w #!hdma_map_line-!hdma_start_line-8
    jsr .byte
    jsr .dummy
    lda.w #$007F
    jsr .byte
    lda !u_tmp
    clc : adc.w #64+14
    jsr .slot
    lda.w #!hdma_end_line-!hdma_map_line-$7F
    jsr .byte
    jsr .dummy
    jsr .room_name
    lda.w #$0001
    jsr .byte
    lda !u_tmp
    clc : adc.w #64+14
    jsr .frame_color
    bra .end
.third:
    ; channel 2: wait until the map's last line, the room name color, then the frame's
    ; colors 6 / 7 of palette 4 again (the buttons below the map use them)
    lda.w #$007F
    jsr .byte
    jsr .dummy
    lda.w #!hdma_end_line-!hdma_start_line-8-$7F
    jsr .byte
    jsr .dummy
    jsr .room_name
    lda.w #$0001
    jsr .byte
    lda.w #64+6
    jsr .frame_color
    lda.w #$0001
    jsr .byte
    lda.w #64+7
    jsr .frame_color
.end:
    lda.w #$0000
    jsr .byte
    inc !u_tmp
    lda !u_tmp
    cmp.w #$0003
    beq .built
    jmp .channel
.built:
    rts

.byte:
    sep #$20
    sta.l !hdma_table,x
    rep #$20
    inx
    rts

; count 1 at the map's last line: room name color 13 / 14 / 15 of palette 0 (channel)
.room_name:
    lda.w #$0001
    jsr .byte
    lda !u_tmp
    clc : adc.w #13
    pha
    jsr .byte
    lda $01,s
    jsr .byte
    pla
    asl
    phx
    tax
    lda.l $7EC000,x           ; as the NMI uploads it
    plx
    jmp .word

; A = CGRAM index: write it, then its map color
.slot:
    pha
    jsr .byte
    lda $01,s
    jsr .byte
    pla
    jsr pm_map_color
    jmp .word

; A = CGRAM index: write it, then its color as the NMI uploads it (the frame's)
.frame_color:
    pha
    jsr .byte
    lda $01,s
    jsr .byte
    pla
    asl
    phx
    tax
    lda.l $7EC000,x
    plx
    jmp .word
.word:
    sta.l !hdma_table,x
    inx : inx
    rts
.dummy:                       ; color 16 (never shown) = black
    lda.w #$1010
    jsr .word
    lda.w #$0000
    jmp .word

; A = CGRAM index 1-31 (palette 0 or 1), or 64+ (palette 4, Tourian's doors: as in
; palette 2). Out: A = the map's color for it. Keeps X.
pm_map_color:
    bit.w #$0040
    beq .palette_0_1
    and.w #$000F
    asl
    phx
    tax
    lda.l $7EC040,x
    plx
    rts
.palette_0_1:
    phx
    pha
    and.w #$000F
    asl
    sta !u_end                ; color * 2
    pla
    and.w #$0010
    lsr : lsr : lsr
    tax
    lda pm_palette_area,x
    sta !u_ref                ; area * 2
    jsr pm_area_color
    plx
    rts

; u_end = color * 2, u_ref = area * 2. Out: A = that color of the area's palette.
; 1 / 2: the area's room colors, 3: walls (white), anything else as in palette 2. Uses X.
pm_area_color:
    lda !u_end
    cmp.w #$0002
    beq .dark
    cmp.w #$0004
    beq .light
    cmp.w #$0006
    beq .wall
    tax
    lda.l $7EC040,x
    rts
.dark:
    ldx !u_ref
    lda pm_area_dark,x
    rts
.light:
    ldx !u_ref
    lda pm_area_light,x
    rts
.wall:
    lda.w #$7FFF              ; white, as on the old pause map
    rts

; Write palettes 2, 4, 5 and 6 of the buffer the NMI uploads. 2: only colors 1-3, the
; rest is shared by the buttons. 4: only colors 1, 2, 3, 5 (Tourian), the rest is the
; frame's. 5, 6: all of them, from palette 2.
pm_buffer_palettes_on:        ; A/X/Y 16-bit, DB = $EA
    lda.l $7EC09E             ; palette 4 colors 8 / 9 = the frame's grays (15 / 14),
    sta.l $7EC090             ; for the border copy (pm_border_tile)
    lda.l $7EC09C
    sta.l $7EC092
    jsr pm_border_tile
    lda.w #$000A              ; Tourian
    sta !u_ref
    ldy.w #$0006
.tourian:
    lda pm_tourian_colors,y
    sta !u_end
    jsr pm_area_color
    pha
    lda !u_end
    tax
    pla
    sta.l $7EC080,x
    dey : dey
    bpl .tourian
    ldy.w #$0000
.palette:
    lda pm_buffer_palettes+2,y
    sta !u_ref
    lda.w #$0002
    sta !u_end
    cpy.w #$0000
    beq .colors               ; palette 2 keeps color 0
    stz !u_end
.colors:
    jsr pm_area_color
    pha
    lda pm_buffer_palettes,y
    clc : adc !u_end
    tax
    pla
    sta.l $7EC000,x
    lda !u_end
    inc : inc
    sta !u_end
    cpy.w #$0000
    bne .all
    cmp.w #$0008              ; palette 2: colors 1-3 only
    beq .next
    bra .colors
.all:
    cmp.w #$0020
    bne .colors
.next:
    iny : iny : iny : iny
    cpy.w #$000C
    bne .palette
    rts

;;; Areas that have been seen: entered (or all, from the initial map reveal setting),
;;; or with any explored tile. Revealed and partially revealed tiles, map icons and
;;; door reveals only show in these, as on the old per-area pause map, where an area
;;; could only be selected once its bit was set.
pm_seen_areas:                ; A/X/Y 16-bit
    lda.l !area_seen_mask
    and.w #$003F
    sta !u_tmp
    ldy.w #$0000              ; area * 2
    ldx.w #$0000              ; area * $100
.area:
    lda !u_tmp
    and pm_area_bits,y
    bne .next
    lda.w #$0080              ; 256 bytes of explored bits, a word at a time
    sta !u_len
.scan:
    lda.l $7ECD52,x
    bne .explored
    inx : inx
    dec !u_len
    bne .scan
    bra .next_scanned
.explored:
    lda !u_tmp
    ora pm_area_bits,y
    sta !u_tmp
.next:
    tya                       ; X = next area * $100
    inc : inc
    xba
    lsr
    tax
    bra .step
.next_scanned:                ; X is already at the next area
.step:
    iny : iny
    cpy.w #$000C
    bne .area
    lda !u_tmp
    sta.l !pm_seen
    rts

pm_area_bits:
    dw $0001, $0002, $0004, $0008, $0010, $0020

; A = area. Returns carry set if it has been seen (pm_seen_areas). Changes A.
pmap_area_seen:
    php
    rep #$30
    phx
    and.w #$00FF
    pha
    lda.l !pm_view
    bne .full_view
    pla                       ; one area: icons of the area shown, as before
    cmp.l $7E1F5B
    beq .yes
    bra .no
.full_view:
    pla
    cmp.w #$0006
    bcs .no
    asl
    tax
    lda.l !pm_seen
    and.l pm_area_bits,x
    beq .no
.yes:
    lda.w #$0001
    bra .store
.no:
    lda.w #$0000
.store:
    sta.l !pm_flag
    plx
    plp
    lda.l !pm_flag
    lsr                       ; carry = seen
    rtl

;;; Animated map tiles
pmap_anim_build:
    php
    rep #$30
    phb
    phk : plb
    phx
    phy
    lda.w #$0015
    sta.l !anim_timer
    lda.w #$0000
    sta.l !anim_state
    sta.l !anim_mask
    lda.l !pm_view
    bne .full_view
    jsr pm_anim_build_area
    jmp .done
.full_view:
    ldy.w #$0000              ; table offset
    stz !u_len                ; entry
.entry:
    tyx
    lda.l !anim_table,x
    cmp.w #$0006
    bcs .next                 ; unused entry ($FFFF)
    asl
    sta !u_cmd                ; area * 2
    lda.l !anim_table+4,x
    cmp.w #$FFFF
    beq .next                 ; both items show the same tile
    lda.l !anim_table+8,x
    tax
    lda.l $7ED870,x
    tyx
    and.l !anim_table+10,x
    and.w #$00FF
    bne .next                 ; the other item is collected
    lda.l !anim_table+2,x
    tax
    lda.l !pm_buf,x
    sta !u_tmp                ; the tile as the map shows it
    tyx
    cmp.l !anim_table+4,x
    beq .revealed
    lda.l !anim_table+12,x
    jsr pm_anim_explored_tile
    cmp !u_tmp
    bne .next                 ; hidden, outline only, or the first item is collected
    lda !u_len
    asl
    tax
    lda pm_anim_bits,x
    xba
    ora pm_anim_bits,x        ; bits n and n+8
    bra .set
.revealed:
    lda !u_len
    asl
    tax
    lda pm_anim_bits,x
.set:
    ora.l !anim_mask
    sta.l !anim_mask
    tyx                       ; work out the tile's column and tilemap row
    lda.l !anim_table+2,x
    lsr
    ldx.w #$0001              ; tilemap row = map row + 1
.divide:
    cmp.w #!cells
    bcc .divided
    sec : sbc.w #!cells
    inx
    bra .divide
.divided:
    pha
    lda !u_len
    asl : asl
    phx
    tax
    pla
    sta.l !anim_cells+2,x     ; tilemap row
    pla
    sta.l !anim_cells,x       ; column
.next:
    tya
    clc : adc.w #$0010
    tay
    inc !u_len
    lda !u_len
    cmp.w #!anim_entries
    beq .done
    jmp .entry
.done:
    ply
    plx
    plb
    plp
    rtl

; A = tile word from the table (palette 2) -> the same tile with its area's palette.
pm_anim_explored_tile:
    and.w #$E3FF
    ldx !u_cmd
    ora pm_explored_palette,x
    rts

pm_anim_bits:
    dw $0001, $0002, $0004, $0008, $0010, $0020, $0040

; Every 27 frames, switch the animated tiles. The new tile goes into pm_buf, so rows and
; columns streamed in later show it too, and to VRAM if it is in the tilemap window.
pmap_anim_tick:
    php
    rep #$30
    phb
    phk : plb
    phx
    phy
    lda.l !anim_timer
    inc
    cmp.w #!anim_interval
    bcs .run
    sta.l !anim_timer
    jmp .done
.run:
    lda.w #$0000
    sta.l !anim_timer
    lda.l !anim_state
    eor.w #$0002
    sta.l !anim_state
    lda.l !anim_mask
    and.w #$00FF
    bne .entries
    jmp .done
.entries:
    lda.l !pm_view
    bne .full_view
    jsr pm_anim_tick_area
    jmp .done
.full_view:
    ldy.w #$0000              ; table offset
    stz !u_len                ; entry
.entry:
    lda !u_len
    asl
    tax
    lda.l !anim_mask
    and pm_anim_bits,x
    bne .active
    jmp .next
.active:
    tyx
    lda.l !anim_table,x
    asl
    sta !u_cmd                ; area * 2
    lda.l !anim_state
    clc : adc.w #$0004
    sta !u_ref                ; +4 / +6: revealed tiles
    lda !u_len
    asl
    tax
    lda.l !anim_mask
    xba
    and pm_anim_bits,x
    beq .tile
    lda !u_ref
    clc : adc.w #$0008        ; +12 / +14: explored tiles
    sta !u_ref
.tile:
    tya
    clc : adc !u_ref
    tax
    lda.l !anim_table,x
    sta !u_tmp
    lda !u_ref
    cmp.w #$000C
    bcc .store
    lda !u_tmp
    jsr pm_anim_explored_tile
    sta !u_tmp
.store:
    tyx
    lda.l !anim_table+2,x
    sta !u_end                ; offset in pm_buf
    tax
    lda !u_tmp
    sta.l !pm_buf,x
    lda !u_len                ; in the tilemap window?
    asl : asl
    tax
    lda.l !anim_cells,x
    sta !c_col
    sec : sbc.l !pm_win_x
    cmp.w #$0040
    bcs .next
    lda.l !anim_cells+2,x
    sta !c_row
    sec : sbc.l !pm_win_t
    cmp.w #$0020
    bcs .next
    lda !c_row                ; VRAM address, as in pm_stream_col / pm_stream_row
    and.w #$001F
    asl #5
    sta !c_tmp
    lda !c_col
    and.w #$003F
    cmp.w #$0020
    bcc .page0
    and.w #$001F
    ora.w #$0400
.page0:
    clc : adc !c_tmp
    clc : adc.w #!vram_map
    pha                       ; VRAM address
    ldx !u_end
    lda.l !pm_buf,x
    jsr pm_tint_word          ; as shown
    pha
    lda !u_len
    asl
    tax
    pla
    sta.l !pm_anim_words,x
    txa
    clc : adc.w #!pm_anim_words&$FFFF
    tay
    ldx.w #!pm_anim_words>>16
    pla
    jsr pm_queue_word_bank
    lda !u_len                ; Y = table offset again
    asl #4
    tay
.next:
    tya
    clc : adc.w #$0010
    tay
    inc !u_len
    lda !u_len
    cmp.w #!anim_entries
    beq .done
    jmp .entry
.done:
    ply
    plx
    plb
    plp
    rtl

;;; Animated tiles with one area shown: the old animated_map_tiles.asm code. The tiles
;;; are on the area map at $7E4000 / VRAM $3000, at the addresses in !anim_vram.
pm_anim_build_area:           ; A/X/Y 16-bit, DB = $EA
    ldy.w #$0000              ; table offset
    stz !u_len                ; entry
.entry:
    tyx
    lda.l !anim_table,x
    cmp.l $7E1F5B
    bne .next                 ; not the area shown (also unused entries, $FFFF)
    lda.l !anim_table+4,x
    cmp.w #$FFFF
    beq .next                 ; both items show the same tile
    lda.l !anim_table+8,x
    tax
    lda.l $7ED870,x
    tyx
    and.l !anim_table+10,x
    and.w #$00FF
    bne .next                 ; the other item is collected
    lda !u_len
    asl
    tax
    lda.l !anim_vram,x
    sec : sbc.w #!vram_map
    asl
    tax
    lda.l $7E4000,x
    sta !u_tmp                ; the tile as the area map shows it
    tyx
    cmp.l !anim_table+4,x
    beq .revealed
    cmp.l !anim_table+12,x
    bne .next
    lda !u_len
    asl
    tax
    lda pm_anim_bits,x
    xba
    ora pm_anim_bits,x        ; bits n and n+8
    bra .set
.revealed:
    lda !u_len
    asl
    tax
    lda pm_anim_bits,x
.set:
    ora.l !anim_mask
    sta.l !anim_mask
.next:
    tya
    clc : adc.w #$0010
    tay
    inc !u_len
    lda !u_len
    cmp.w #!anim_entries
    bne .entry
    rts

pm_anim_tick_area:            ; A/X/Y 16-bit, DB = $EA. The tiles come straight from the table.
    ldy.w #$0000              ; table offset
    stz !u_len                ; entry
.entry:
    lda !u_len
    asl
    tax
    lda.l !anim_mask
    and pm_anim_bits,x
    beq .next
    lda.l !anim_state
    clc : adc.w #$0004
    sta !u_ref                ; +4 / +6: revealed tiles
    lda.l !anim_mask
    xba
    and pm_anim_bits,x
    beq .tile
    lda !u_ref
    clc : adc.w #$0008        ; +12 / +14: explored tiles
    sta !u_ref
.tile:
    lda.l !anim_vram,x
    pha
    tya
    clc : adc !u_ref
    clc : adc.w #!anim_table&$FFFF
    tax                       ; source: the tile in the table (bank $DF)
    pla
    phy
    txy
    ldx.w #!anim_table>>16
    jsr pm_queue_word_bank
    ply
.next:
    tya
    clc : adc.w #$0010
    tay
    inc !u_len
    lda !u_len
    cmp.w #!anim_entries
    bne .entry
    rts

; Queue one word from bank X, address Y, to VRAM (A)
pm_queue_word_bank:
    pha
    phx
    lda.l $7E0330
    tax
    lda.w #$0002
    sta $D0,x
    tya
    sta $D2,x
    pla
    sta $D4,x
    pla
    sta $D5,x
    txa
    clc : adc.w #$0007
    sta.l $7E0330
    rts

; Queue one word from bank $70 (Y) to VRAM (A)
pm_queue_word:
    pha
    lda.l $7E0330
    tax
    lda.w #$0002
    sta $D0,x
    tya
    sta $D2,x
    lda.w #!pm_buf>>16
    sta $D4,x
    pla
    sta $D5,x
    txa
    clc : adc.w #$0007
    sta.l $7E0330
    rts

print "Full pause map code ends at: $", pc
assert pc() <= !pm_code_end
