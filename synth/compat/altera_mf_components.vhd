-- Stand-in for Intel's altera_mf_components package, for synthesising the MiSTer X68000 core with Vivado.
-- Compile into library "altera_mf". It declares only altsyncram, with every generic and port the core's RAM
-- wrappers use; the component binds to the SystemVerilog module altsyncram (altsyncram.sv), also compiled into
-- altera_mf. Generics the core sets but the model ignores (device family, block type, clear and clock-enable
-- options, read-during-write modes) are declared so the generic maps elaborate unchanged.
library ieee;
use ieee.std_logic_1164.all;

package altera_mf_components is
  component altsyncram
    generic (
      address_aclr_a                     : string  := "NONE";
      address_aclr_b                     : string  := "NONE";
      address_reg_b                      : string  := "CLOCK1";
      byte_size                          : natural := 8;
      byteena_reg_b                      : string  := "CLOCK1";
      clock_enable_core_a                : string  := "USE_INPUT_CLKEN";
      clock_enable_core_b                : string  := "USE_INPUT_CLKEN";
      clock_enable_input_a               : string  := "NORMAL";
      clock_enable_input_b               : string  := "NORMAL";
      clock_enable_output_a              : string  := "NORMAL";
      clock_enable_output_b              : string  := "NORMAL";
      indata_reg_b                       : string  := "CLOCK1";
      init_file                          : string  := "UNUSED";
      init_file_layout                   : string  := "PORT_A";
      intended_device_family             : string  := "Cyclone V";
      lpm_hint                           : string  := "UNUSED";
      lpm_type                           : string  := "altsyncram";
      numwords_a                         : natural := 0;
      numwords_b                         : natural := 0;
      operation_mode                     : string  := "BIDIR_DUAL_PORT";
      outdata_aclr_a                     : string  := "NONE";
      outdata_aclr_b                     : string  := "NONE";
      outdata_reg_a                      : string  := "UNREGISTERED";
      outdata_reg_b                      : string  := "UNREGISTERED";
      power_up_uninitialized             : string  := "FALSE";
      ram_block_type                     : string  := "AUTO";
      rdcontrol_reg_b                    : string  := "CLOCK1";
      read_during_write_mode_mixed_ports : string  := "DONT_CARE";
      read_during_write_mode_port_a      : string  := "NEW_DATA_NO_NBE_READ";
      read_during_write_mode_port_b      : string  := "NEW_DATA_NO_NBE_READ";
      width_a                            : natural := 8;
      width_b                            : natural := 8;
      width_byteena_a                    : natural := 1;
      width_byteena_b                    : natural := 1;
      widthad_a                          : natural := 8;
      widthad_b                          : natural := 8;
      wrcontrol_wraddress_reg_b          : string  := "CLOCK1"
    );
    port (
      address_a : in  std_logic_vector(widthad_a-1 downto 0);
      address_b : in  std_logic_vector(widthad_b-1 downto 0) := (others => '1');
      byteena_a : in  std_logic_vector(width_byteena_a-1 downto 0) := (others => '1');
      byteena_b : in  std_logic_vector(width_byteena_b-1 downto 0) := (others => '1');
      clock0    : in  std_logic := '1';
      clock1    : in  std_logic := '1';
      clocken0  : in  std_logic := '1';
      clocken1  : in  std_logic := '1';
      data_a    : in  std_logic_vector(width_a-1 downto 0) := (others => '1');
      data_b    : in  std_logic_vector(width_b-1 downto 0) := (others => '1');
      rden_a    : in  std_logic := '1';
      rden_b    : in  std_logic := '1';
      wren_a    : in  std_logic := '0';
      wren_b    : in  std_logic := '0';
      q_a       : out std_logic_vector(width_a-1 downto 0);
      q_b       : out std_logic_vector(width_b-1 downto 0)
    );
  end component;
end package altera_mf_components;
