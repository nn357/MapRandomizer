;; Animated Maptiles for pause map double_item rooms
;; nn_357

lorom
arch 65816

!bank_df_free_space_start = $dfe212 ; this location must match fn write_double_item_table in map_tiles.rs
!bank_df_free_space_end = $dfe3c2

!interval = #$001B
!current_area = $7e1f5b    
!animate_mask = $7ef5a0
!tile_timer = $7ef5a2      
!tile_state = $7ef5a4

;;; Vanilla hooks

org $82913B     ;;; $9120: Pause menu - index 0: map screen ;;;
    jsl AnimateTile
    nop
    nop                    

org $82941e     ;;; ;;; $93C3: Load pause menu map tilemap and area label ;;;
    jsl BuildAnimateBitMask
    nop 
    nop 
    nop 
    nop
    
    
;;; Custom code

org !bank_df_free_space_start

; the contents of this table is modified by fn write_double_item_table in map_tiles.rs
;
; +0	area index [table is generated in area order of the rooms]
;	+2	byte offset of the tile in the full pause map grid (full_pause_map.asm)
;	+4	tile_a, the priority tile, revealed (palette 7). $FFFF if both items are the same type, so it never matches and tries to flip a tile to an identical tile
;	+6	tile_b, the other item’s tile, revealed (palette 7)
;	+8	byte offset of tile_b’s item in the collected-items array at $7ED870
;	+10	bit mask for tile_b’s item within that byte
;	+12	tile_a for visited tiles (palette 2). $FFFF if same type
;	+14	tile_b for visited tiles (palette 2)

; Padding: unused entries are $FFFF, $0000, $FFFF, $0000, $0000, $0000, $FFFF, $0000.

DoubleItemTable: 
  dw $0000, $0000, $0000, $0000, $0000, $0000, $0000, $0000 ; Billy Mays
  dw $0000, $0000, $0000, $0000, $0000, $0000, $0000, $0000 ; West Sand Pit
  dw $0000, $0000, $0000, $0000, $0000, $0000, $0000, $0000 ; Watering Hole
  dw $0000, $0000, $0000, $0000, $0000, $0000, $0000, $0000 ; Green Pirates Shaft
  dw $0000, $0000, $0000, $0000, $0000, $0000, $0000, $0000 ; Green Brinstar Reserve
  dw $0000, $0000, $0000, $0000, $0000, $0000, $0000, $0000 ; Norfair Reserve
  dw $0000, $0000, $0000, $0000, $0000, $0000, $0000, $0000 ; Bomb Torizo (when it's an objective)
DoubleItemTableEnd:

; VRAM address of each entry's tile on its own area's map, for when one area is shown
; (pause map mode Classic / Hybrid). Written by write_double_item_table in map_tiles.rs;
; full_pause_map.asm reads it at $DFE282.
AreaVramTable:
  dw $0000, $0000, $0000, $0000, $0000, $0000, $0000
assert AreaVramTable == $DFE282

; The animation itself is in full_pause_map.asm (the pause map shows the full map, so
; +2 above is the tile's offset in its grid, not a VRAM address). Mask and timer
; RAM ($7EF5A0-$7EF5A5) are used there.

BuildAnimateBitMask:          ; after the pause map is built ($8293C3)
  pha
  jsl $EAE9A0                 ; full_pause_map.asm: pmap_anim_build
  pla
  cmp #$0007  ;
  bmi .skip   ; hijacked code. (dont' think this does anything in MapRando anyway, it's for Debug options but restore it regardless.)
  lda #$0000  ;
.skip
  rtl

AnimateTile:                  ; every frame on the map screen
  jsl $EAE9A4                 ; full_pause_map.asm: pmap_anim_tick
  lda #$0000
  sta $0763                   ; hijacked code
  rtl

assert pc() <= !bank_df_free_space_end