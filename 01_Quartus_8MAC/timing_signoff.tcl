# All-corner routed analysis. Clock and CDC constraints remain explicit in SDC.
package require ::quartus::project
package require ::quartus::sta
package require ::quartus::report
project_open -revision de10_lite_ft232h de10_lite_ft232h
load_report
create_timing_netlist
read_sdc
if {![info exists ft232h_checked_endpoints] || $ft232h_checked_endpoints != 46} {
    error "DE10_INCOMPLETE_CDC_ENDPOINT_AUDIT"
}
update_timing_netlist
if {[get_collection_size [get_clocks *]] != 3} {error "DE10_CLOCK_COUNT_EXPECTED_THREE"}
file mkdir reports
report_clocks -file reports/clocks.rpt
report_sdc -file reports/applied_sdc.rpt
report_sdc -ignored -file reports/ignored_sdc.rpt
report_clock_transfers -file reports/clock_transfers.rpt
report_ucp -summary -file reports/unconstrained_summary.rpt
report_ucp -file reports/unconstrained_paths.rpt
check_timing -include {no_clock multiple_clock generated_clock no_input_delay no_output_delay partial_input_delay partial_output_delay loops} -file reports/check_timing.rpt
proc panel_id {label} {
    foreach panel [get_report_panel_names] {
        if {$panel eq $label || [string match "*||$label" $panel]} {return [get_report_panel_id $panel]}
    }
    return -1
}
proc normal_sync_check {machine corner label source_pattern sink_pattern expected {source_expected -1}} {
    if {$source_expected < 0} {set source_expected $expected}
    set source [get_registers -nowarn $source_pattern]
    set sink [get_registers -nowarn $sink_pattern]
    set nsource [get_collection_size $source]
    set nsink [get_collection_size $sink]
    if {$nsource != $source_expected || $nsink != $expected} {error "DE10_NORMAL_SYNC_ENDPOINT_COUNT $label"}
    foreach analysis {setup hold} {
        set paths [get_timing_paths -$analysis -from $source -to $sink -npaths $expected -nworst 1]
        set npaths [get_collection_size $paths]
        if {$npaths != $expected} {error "DE10_NORMAL_SYNC_PATH_COUNT $label/$analysis expected=$expected actual=$npaths"}
        set minimum 999999.0
        foreach_in_collection path $paths {
            set slack [get_path_info -slack $path]
            if {$slack < $minimum} {set minimum $slack}
        }
        puts $machine "SYNC\t$corner\t${label}_${analysis}\t$nsource\t$nsink\t$npaths\t$minimum"
    }
}
proc bounded_data_check {machine corner fifo width} {
    for {set bit 0} {$bit < $width} {incr bit} {
        set source [get_registers -nowarn "*|async_byte_fifo:${fifo}|mem~[expr {$bit + 1}]"]
        set sink [get_registers -nowarn [format {*|async_byte_fifo:%s|rdata[%d]} $fifo $bit]]
        if {[get_collection_size $source] != 1 || [get_collection_size $sink] != 1} {
            error "DE10_DATA_BIT_ENDPOINT_COUNT $fifo/$bit"
        }
        set paths [get_timing_paths -setup -from $source -to $sink -npaths 1 -nworst 1]
        if {[get_collection_size $paths] != 1} {error "DE10_DATA_BIT_PATH_COUNT $fifo/$bit"}
        foreach_in_collection path $paths {
            set from [get_clock_info -name [get_path_info -from_clock $path]]
            set to [get_clock_info -name [get_path_info -to_clock $path]]
            set expected_from $::ft232h_generated_clock_name
            set expected_to CORE_CLK50
            if {$fifo eq "tx_fifo"} {set expected_from CORE_CLK50; set expected_to $::ft232h_generated_clock_name}
            if {$from ne $expected_from || $to ne $expected_to} {error "DE10_DATA_BIT_WRONG_DOMAINS $fifo/$bit"}
            puts $machine "DATA\t$corner\t$fifo\t$bit\t[get_path_info -slack $path]\t[get_path_info -data_delay $path]\t$from\t$to"
        }
    }
    # mem~0 is the read-domain RAM selector. Its normal setup AND hold must
    # remain timed; it is deliberately absent from the 17 bundled-data cuts.
    normal_sync_check $machine $corner "${fifo}_memory_read_selector" \
        "*|async_byte_fifo:${fifo}|mem~0" "*|async_byte_fifo:${fifo}|rdata\[*\]" $width 1
}
proc domain_check {machine corner name clock} {
    foreach analysis {setup hold} {
        set paths [get_timing_paths -$analysis -from_clock $clock -to_clock $clock -npaths 1 -nworst 1]
        if {[get_collection_size $paths] != 1} {error "DE10_ACTIVE_DOMAIN_NO_PATH $name/$analysis"}
        foreach_in_collection path $paths {
            puts $machine "DOMAIN\t$corner\t$name\t$analysis\t[get_path_info -slack $path]"
        }
    }
}
proc io_check {machine corner direction port} {
    set pin [get_ports $port]
    if {[get_collection_size $pin] != 1} {error "DE10_IO_ENDPOINT_COUNT $port"}
    foreach analysis {setup hold} {
        if {$direction eq "input"} {
            set paths [get_timing_paths -$analysis -from $pin -to_clock $::ft232h_generated_clock_name -npaths 1 -nworst 1]
        } else {
            set paths [get_timing_paths -$analysis -from_clock $::ft232h_generated_clock_name -to $pin -npaths 1 -nworst 1]
        }
        if {[get_collection_size $paths] != 1} {error "DE10_IO_PATH_COUNT $direction/$port/$analysis"}
        foreach_in_collection path $paths {
            puts $machine "IO\t$corner\t$direction\t$port\t$analysis\t[get_path_info -slack $path]"
        }
    }
}
set machine [open timing_machine.tsv w]
foreach_in_collection reg $ft232h_vendor_lock_latch {
    puts $machine "EVENT_LATCH\t[get_node_info -name $reg]\t[get_collection_size $ft232h_vendor_lock_latch]"
}
foreach_in_collection clk [get_clocks *] {
    puts $machine "CLOCK\t[get_clock_info -name $clk]\t[get_clock_info -period $clk]\t[get_clock_info -master_clock $clk]"
}
foreach target {*phasedone_state* *internal_phasestep*} {
    set count [get_collection_size [get_registers -nowarn $target]]
    if {$count != 0} {error "DE10_UNEXPECTED_LIVE_VENDOR_PHASE_STATE $target"}
    puts $machine "VENDOR\t$target\t$count"
}
set corners [get_available_operating_conditions -all]
set n 0
foreach_in_collection corner $corners {
    set_operating_conditions $corner
    update_timing_netlist
    set name [get_operating_conditions_info -display_name $corner]
    puts $machine "CORNER\t$n\t$name"
    puts "DE10_CORNER_BEGIN $n $name"
    perform_analysis -setup -hold -recovery -removal
    foreach analysis {setup hold recovery removal mpw} {
        set panel "DE10_${n}_${analysis}"
        create_timing_summary -$analysis -panel_name $panel -file "reports/${n}_${analysis}_summary.rpt"
        set id [panel_id $panel]
        set count 0
        if {$id >= 0} {set count [get_number_of_rows -id $id]}
        if {$count < 2} {
            if {$analysis ne "recovery" && $analysis ne "removal"} {error "DE10_ACTIVE_ANALYSIS_EMPTY $analysis"}
            set report [open "reports/${n}_${analysis}_summary.rpt" r]
            set report_text [read $report]
            close $report
            if {![string match "*No paths to report*" $report_text]} {error "DE10_EMPTY_ANALYSIS_NOT_EXPLAINED $analysis"}
            puts $machine "ANALYSIS\t$n\t$analysis\tn/a\tn/a\tn/a"
        } else {
            for {set row 1} {$row < $count} {incr row} {
                set cells [get_report_panel_row -id $id -row $row]
                # Native summary columns are Clock, Slack, Endpoint TNS.
                puts $machine "ANALYSIS\t$n\t$analysis\t[lindex $cells 0]\t[lindex $cells 1]\t[lindex $cells 2]"
            }
        }
        if {$analysis eq "mpw"} {
            report_min_pulse_width -nworst 20 -file "reports/${n}_${analysis}_paths.rpt"
        } else {
            report_timing -$analysis -npaths 20 -detail full_path -file "reports/${n}_${analysis}_paths.rpt"
        }
    }
    set skew [report_max_skew -detail full_path -npaths 20 -file "reports/${n}_max_skew.rpt"]
    puts $machine "AUX\t$n\tmax_skew\t[lindex $skew 0]\t[lindex $skew 1]"
    report_net_delay -nworst 100 -file "reports/${n}_net_delay.rpt"
    foreach fifo {rx_fifo tx_fifo} {
        foreach pair {{wgray_rmeta wgray_rsync} {rgray_wmeta rgray_wsync}} {
            lassign $pair from to
            normal_sync_check $machine $n "${fifo}_${from}_to_${to}" \
                "*|async_byte_fifo:${fifo}|${from}\[*\]" "*|async_byte_fifo:${fifo}|${to}\[*\]" 10
        }
    }
    normal_sync_check $machine $n drain_second_stage {*|drain_meta_core} {*|drain_sync_core} 1
    normal_sync_check $machine $n core_reset_second_stage {*|reset_sync:core_rst|sync_ff[0]} {*|reset_sync:core_rst|sync_ff[1]} 1
    normal_sync_check $machine $n ft_reset_second_stage {*|reset_sync:ft_rst|sync_ff[0]} {*|reset_sync:ft_rst|sync_ff[1]} 1
    bounded_data_check $machine $n rx_fifo 8
    bounded_data_check $machine $n tx_fifo 9
    domain_check $machine $n CORE_CLK50 CORE_CLK50
    domain_check $machine $n FT_INTERNAL $ft232h_generated_clock_name
    foreach port {ft_rxf_n ft_txe_n} {io_check $machine $n input $port}
    for {set bit 0} {$bit < 8} {incr bit} {
        set port [format {ft_data[%d]} $bit]
        io_check $machine $n input $port
        io_check $machine $n output $port
    }
    foreach port {ft_rd_n ft_wr_n ft_oe_n ft_siwu_n} {io_check $machine $n output $port}
    # Preserve a full native edge report to audit setup and the intervening
    # hold edge independently of a positive numerical slack.
    foreach analysis {setup hold} {
        report_timing -$analysis -from_clock $ft232h_generated_clock_name -to [get_ports ft_wr_n] -npaths 1 -detail full_path -file "reports/${n}_ft_wr_${analysis}_edge.rpt"
    }
    report_exceptions -setup -file "reports/${n}_exceptions.rpt"
    incr n
}
puts $machine "COMPLETE\t$n"
close $machine
if {$n < 1} {error "DE10_NO_OPERATING_CORNERS"}
puts "DE10_ROUTED_TIMING_REPORT_COMPLETE corners=$n endpoints=46 clocks=3 bundled_data_bits=17"
delete_timing_netlist
project_close -dont_export_assignments
