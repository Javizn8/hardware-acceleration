# program_nexys_a7.tcl
# Program the Nexys A7-100T with the FPGA-light final bitstream.
# Usage: vivado -mode batch -source program_nexys_a7.tcl

# Determine the directory where this script resides
set script_dir [file dirname [file normalize [info script]]]

# Build the path to the bitstream relative to this script
set bitstream [file join $script_dir falcon_gr_heep_final_light_nexys_a7_100t.bit]
set part "xc7a100t"

# Verify the bitstream file exists
if {![file exists $bitstream]} {
    puts "ERROR: Bitstream file not found: $bitstream"
    puts "       Ensure this script and the .bit file are in the same directory."
    exit 1
}

puts "=============================================="
puts "  Nexys A7-100T FPGA-light final programmer"
puts "=============================================="
puts ""
puts "INFO: Part:       $part"
puts "INFO: Bitstream:  $bitstream"
puts ""

# Open hardware manager
if {[catch {open_hw_manager}]} {
    open_hw
}

# Connect to hardware server
connect_hw_server
puts "INFO: Connected to hardware server."

# Get available hardware targets
set hw_targets [get_hw_targets]
if {[llength $hw_targets] == 0} {
    puts "ERROR: No hardware targets found."
    puts "       Check that the Nexys A7-100T is connected and powered on."
    disconnect_hw_server
    exit 1
}

# Find the xc7a100t device
set hw_device_found 0
foreach hw_target $hw_targets {
    puts "INFO: Trying hardware target $hw_target"
    current_hw_target $hw_target

    # Try to open the target (retry up to 3 times)
    set hw_target_opened 0
    for {set try 1} {$try <= 3} {incr try} {
        if {[catch {open_hw_target} res] == 0} {
            set hw_target_opened 1
            break
        }
    }
    if {!$hw_target_opened} {
        puts "WARNING: Unable to open target $hw_target after 3 tries. Skipping."
        continue
    }
    puts "INFO: Opened hardware target $hw_target."

    # Search for the matching FPGA device
    foreach hw_device [get_hw_devices] {
        if {[string first $part [get_property PART $hw_device]] == 0} {
            puts "INFO: Found device $hw_device ($part)."
            current_hw_device $hw_device
            set hw_device_found 1
            break
        }
    }

    if {$hw_device_found} {
        break
    } else {
        puts "INFO: Part not found on this target. Trying next."
        close_hw_target
    }
}

if {!$hw_device_found} {
    puts "ERROR: No $part FPGA found on any connected target."
    puts "       Check USB-JTAG cable and ensure the Nexys A7-100T is powered on."
    close_hw_target
    disconnect_hw_server
    exit 1
}

# Program the device
puts ""
puts "INFO: Programming device $hw_device with:"
puts "      $bitstream"

set_property PROGRAM.FILE $bitstream [current_hw_device]
program_hw_devices [current_hw_device]

# Cleanup
close_hw_target
disconnect_hw_server

puts ""
puts "=============================================="
puts "  SUCCESS: Nexys A7-100T programmed!"
puts "  Bitstream: falcon_gr_heep_final_light_nexys_a7_100t.bit"
puts "=============================================="
