# Candidate two-clock timing constraints. No asynchronous clock-group cut.
# FT232H DS v2.2 table 4.1: 60 MHz, tCO=0..9 ns, setup=7.5 ns, hold=0 ns.
# Source: https://www.ftdichip.cn/Support/Documents/DataSheets/ICs/DS_FT232H.pdf
create_clock -name CORE_CLK50 -period 20.000 [get_ports {clk50}]
create_clock -name FT_CLK60 -period 16.667 [get_ports {ft_clk}]
derive_pll_clocks
set ft232h_generated_clock_name ""
foreach_in_collection clk [get_clocks *] {
    if {[get_clock_info -master_clock $clk] eq "FT_CLK60"} {
        if {$ft232h_generated_clock_name ne ""} {error "DE10_MULTIPLE_FT_PLL_CLOCKS"}
        set ft232h_generated_clock_name [get_clock_info -name $clk]
        if {abs([get_clock_info -period $clk] - 16.667) > 0.002} {error "DE10_FT_PLL_WRONG_PERIOD"}
    }
}
if {$ft232h_generated_clock_name eq "" || [get_collection_size [get_clocks *]] != 3} {
    error "DE10_EXPECTED_CORE_REFERENCE_AND_PLL_CLOCKS"
}
derive_clock_uncertainty
# Add the documented engineering jitter margin to reference/generated FT
# transfers as well as their internal paths; native PLL uncertainty is retained.
foreach ft_from [list FT_CLK60 $ft232h_generated_clock_name] {
    foreach ft_to [list FT_CLK60 $ft232h_generated_clock_name] {
        set_clock_uncertainty -setup -add -from [get_clocks $ft_from] -to [get_clocks $ft_to] 0.200000
        set_clock_uncertainty -hold -add -from [get_clocks $ft_from] -to [get_clocks $ft_to] 0.200000
    }
}
# The internal clock advances the FTDI reference. The FTDI rising edge just
# after an internal edge consumes the PREVIOUS internal cycle's outputs.
# New output data/strobes target the following FTDI edge; preserve the hold
# requirement at the intervening edge. Limit the edge adjustment to the 12
# physical output ports, never internal paths or external input setup/hold.
set ft232h_outputs [get_ports {ft_data[*] ft_rd_n ft_wr_n ft_oe_n ft_siwu_n}]
if {[get_collection_size $ft232h_outputs] != 12} {error "DE10_FT_OUTPUT_COUNT"}
set_multicycle_path -setup -end 2 -from [get_clocks $ft232h_generated_clock_name] -to $ft232h_outputs
# Leave hold at its default value zero. The setup adjustment must retain the
# intervening FTDI edge for hold; adding hold1 would move it back one period.
# Exact collection sizes fail closed if hierarchy changes or logic disappears.
# Stage generator keeps top FIFO_ADDR_BITS=9, so each Gray pointer is 10 bits.
set ft232h_checked_endpoints 0
proc ft232h_require_regs {label pattern expected} {
    set regs [get_registers -nowarn $pattern]
    set actual [get_collection_size $regs]
    if {$actual != $expected} {
        error "FT232H_CDC_ENDPOINT_COUNT $label expected=$expected actual=$actual pattern=$pattern"
    }
    incr ::ft232h_checked_endpoints
    puts "FT232H_CDC_ENDPOINT_OK $label count=$actual"
    return $regs
}
set_input_delay -clock FT_CLK60 -min -1.000000 [get_ports {ft_rxf_n ft_txe_n ft_data[*]}]
set_input_delay -clock FT_CLK60 -max 10.000000 [get_ports {ft_rxf_n ft_txe_n ft_data[*]}]
set_output_delay -clock FT_CLK60 -min 1.000000 [get_ports {ft_data[*] ft_rd_n ft_wr_n ft_oe_n ft_siwu_n}]
set_output_delay -clock FT_CLK60 -max 10.500000 [get_ports {ft_data[*] ft_rd_n ft_wr_n ft_oe_n ft_siwu_n}]
# Only asynchronous reset assertion and single-bit event first stages are cut.
set core_reset_regs [ft232h_require_regs core_reset {*|reset_sync:core_rst|sync_ff[*]} 2]
set ft_reset_regs [ft232h_require_regs ft_reset {*|reset_sync:ft_rst|sync_ff[*]} 2]
set_false_path -from [get_ports {resetn}] -to $core_reset_regs
set_false_path -from [get_ports {resetn}] -to $ft_reset_regs
set ft232h_pll_locked_pin [get_pins -nowarn {ft_clock_pll|pll|auto_generated|pll1|locked}]
if {[get_collection_size $ft232h_pll_locked_pin] != 1} {error "DE10_PLL_LOCKED_ENDPOINT_COUNT"}
set_false_path -through $ft232h_pll_locked_pin -to $core_reset_regs
set_false_path -through $ft232h_pll_locked_pin -to $ft_reset_regs
# Vendor ALTPLL lock-event latch: D=1, clocked by raw LOCKED, cleared by
# asynchronous reset. This is not a periodic data clock. Only its reset path
# is excluded; its exact generated source and no_clock entry are audited.
set ft232h_vendor_lock_latch [get_registers -nowarn {de10_ft_clock_pll:ft_clock_pll|altpll:pll|altpll_qr22:auto_generated|pll_lock_sync}]
if {[get_collection_size $ft232h_vendor_lock_latch] != 1} {error "DE10_VENDOR_LOCK_LATCH_COUNT"}
set_false_path -from [get_ports {resetn}] -to $ft232h_vendor_lock_latch
set drain_source [ft232h_require_regs drain_source {*|ft245_sync_phy:phy|tx_drained_toggle} 1]
set drain_sink [ft232h_require_regs drain_sink {*|drain_meta_core} 1]
set_false_path -from $drain_source -to $drain_sink
# Four Gray pointer buses: bounded skew and propagation, no blanket false path.
# 13.000 ns is below the faster 16.667 ns source clock period.
set gray_source [ft232h_require_regs rx_fifo_wgray {*|async_byte_fifo:rx_fifo|wgray[*]} 10]
set gray_sink [ft232h_require_regs rx_fifo_wgray_rmeta {*|async_byte_fifo:rx_fifo|wgray_rmeta[*]} 10]
set_max_delay -from $gray_source -to $gray_sink 13.000
set_net_delay -from $gray_source -to $gray_sink -max 13.000
set_min_delay -from $gray_source -to $gray_sink -100.000
set_max_skew -from $gray_source -to $gray_sink 13.000
set gray_source [ft232h_require_regs rx_fifo_rgray {*|async_byte_fifo:rx_fifo|rgray[*]} 10]
set gray_sink [ft232h_require_regs rx_fifo_rgray_wmeta {*|async_byte_fifo:rx_fifo|rgray_wmeta[*]} 10]
set_max_delay -from $gray_source -to $gray_sink 13.000
set_net_delay -from $gray_source -to $gray_sink -max 13.000
set_min_delay -from $gray_source -to $gray_sink -100.000
set_max_skew -from $gray_source -to $gray_sink 13.000
set gray_source [ft232h_require_regs tx_fifo_wgray {*|async_byte_fifo:tx_fifo|wgray[*]} 10]
set gray_sink [ft232h_require_regs tx_fifo_wgray_rmeta {*|async_byte_fifo:tx_fifo|wgray_rmeta[*]} 10]
set_max_delay -from $gray_source -to $gray_sink 13.000
set_net_delay -from $gray_source -to $gray_sink -max 13.000
set_min_delay -from $gray_source -to $gray_sink -100.000
set_max_skew -from $gray_source -to $gray_sink 13.000
set gray_source [ft232h_require_regs tx_fifo_rgray {*|async_byte_fifo:tx_fifo|rgray[*]} 10]
set gray_sink [ft232h_require_regs tx_fifo_rgray_wmeta {*|async_byte_fifo:tx_fifo|rgray_wmeta[*]} 10]
set_max_delay -from $gray_source -to $gray_sink 13.000
set_net_delay -from $gray_source -to $gray_sink -max 13.000
set_min_delay -from $gray_source -to $gray_sink -100.000
set_max_skew -from $gray_source -to $gray_sink 13.000
set_output_delay -clock CORE_CLK50 -max 2.000 [get_ports {led[*]}]
set_output_delay -clock CORE_CLK50 -min 0.000 [get_ports {led[*]}]
# The FIFO memory forwarding registers are write-clocked bundled data.
# Two synchronized Gray-pointer stages prevent a read before data settles.
# Bound these proven native edges below two destination cycles; do not
# cut RAM read-address, read-output, or unrelated CORE/FT register paths.
set data_source [ft232h_require_regs rx_fifo_data_source_0 {*|async_byte_fifo:rx_fifo|mem~1} 1]
set data_sink [ft232h_require_regs rx_fifo_data_sink_0 {*|async_byte_fifo:rx_fifo|rdata[0]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs rx_fifo_data_source_1 {*|async_byte_fifo:rx_fifo|mem~2} 1]
set data_sink [ft232h_require_regs rx_fifo_data_sink_1 {*|async_byte_fifo:rx_fifo|rdata[1]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs rx_fifo_data_source_2 {*|async_byte_fifo:rx_fifo|mem~3} 1]
set data_sink [ft232h_require_regs rx_fifo_data_sink_2 {*|async_byte_fifo:rx_fifo|rdata[2]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs rx_fifo_data_source_3 {*|async_byte_fifo:rx_fifo|mem~4} 1]
set data_sink [ft232h_require_regs rx_fifo_data_sink_3 {*|async_byte_fifo:rx_fifo|rdata[3]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs rx_fifo_data_source_4 {*|async_byte_fifo:rx_fifo|mem~5} 1]
set data_sink [ft232h_require_regs rx_fifo_data_sink_4 {*|async_byte_fifo:rx_fifo|rdata[4]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs rx_fifo_data_source_5 {*|async_byte_fifo:rx_fifo|mem~6} 1]
set data_sink [ft232h_require_regs rx_fifo_data_sink_5 {*|async_byte_fifo:rx_fifo|rdata[5]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs rx_fifo_data_source_6 {*|async_byte_fifo:rx_fifo|mem~7} 1]
set data_sink [ft232h_require_regs rx_fifo_data_sink_6 {*|async_byte_fifo:rx_fifo|rdata[6]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs rx_fifo_data_source_7 {*|async_byte_fifo:rx_fifo|mem~8} 1]
set data_sink [ft232h_require_regs rx_fifo_data_sink_7 {*|async_byte_fifo:rx_fifo|rdata[7]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs tx_fifo_data_source_0 {*|async_byte_fifo:tx_fifo|mem~1} 1]
set data_sink [ft232h_require_regs tx_fifo_data_sink_0 {*|async_byte_fifo:tx_fifo|rdata[0]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs tx_fifo_data_source_1 {*|async_byte_fifo:tx_fifo|mem~2} 1]
set data_sink [ft232h_require_regs tx_fifo_data_sink_1 {*|async_byte_fifo:tx_fifo|rdata[1]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs tx_fifo_data_source_2 {*|async_byte_fifo:tx_fifo|mem~3} 1]
set data_sink [ft232h_require_regs tx_fifo_data_sink_2 {*|async_byte_fifo:tx_fifo|rdata[2]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs tx_fifo_data_source_3 {*|async_byte_fifo:tx_fifo|mem~4} 1]
set data_sink [ft232h_require_regs tx_fifo_data_sink_3 {*|async_byte_fifo:tx_fifo|rdata[3]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs tx_fifo_data_source_4 {*|async_byte_fifo:tx_fifo|mem~5} 1]
set data_sink [ft232h_require_regs tx_fifo_data_sink_4 {*|async_byte_fifo:tx_fifo|rdata[4]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs tx_fifo_data_source_5 {*|async_byte_fifo:tx_fifo|mem~6} 1]
set data_sink [ft232h_require_regs tx_fifo_data_sink_5 {*|async_byte_fifo:tx_fifo|rdata[5]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs tx_fifo_data_source_6 {*|async_byte_fifo:tx_fifo|mem~7} 1]
set data_sink [ft232h_require_regs tx_fifo_data_sink_6 {*|async_byte_fifo:tx_fifo|rdata[6]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs tx_fifo_data_source_7 {*|async_byte_fifo:tx_fifo|mem~8} 1]
set data_sink [ft232h_require_regs tx_fifo_data_sink_7 {*|async_byte_fifo:tx_fifo|rdata[7]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
set data_source [ft232h_require_regs tx_fifo_data_source_8 {*|async_byte_fifo:tx_fifo|mem~9} 1]
set data_sink [ft232h_require_regs tx_fifo_data_sink_8 {*|async_byte_fifo:tx_fifo|rdata[8]} 1]
set_max_delay -from $data_source -to $data_sink 13.000
# Mapped forwarding includes a read mux: bound the full data path, not a nonexistent direct net.
set_min_delay -from $data_source -to $data_sink -100.000
if {$ft232h_checked_endpoints != 46} {error "FT232H_CDC_INCOMPLETE_ENDPOINT_AUDIT"}
puts "FT232H_CDC_COLLECTIONS_PASS count=$ft232h_checked_endpoints"
# FIFO dual-port data storage and reset release crossings require post-map CDC review.
# Full build checks routed timing separately from actual-board qualification.
