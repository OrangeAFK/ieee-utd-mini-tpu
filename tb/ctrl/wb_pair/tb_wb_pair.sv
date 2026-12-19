// tb_wb_pair: unit bench for wb_pair.
//
// DUT          rtl/ctrl/wb_pair/wb_pair.sv, AW = 10
// Reference    two plain arrays of 1,024 x 64 bits in the bench, one per half. Writes go to
//              half ~active; every read of half active is checked exactly RD_LAT cycles later.
// Assertions   rdata is not X, RD_LAT cycles after reading an address written in the active
//              half. The bench only flips active when no read is in flight.
// Must hit     addresses 0 and 1,023 in both halves; a write and a read in the same cycle; a
//              flip of active followed at once by a read.
// Done when    every task below passes and synthesized alone wb_pair shows 4 RAMB36E1.
// Spec         docs/verification.md, section 6.5. docs/architecture.md, section 6.5.
//
// Each test in the plan is a task below; the initial block runs them in order.
// Bench rules: docs/verification.md, section 2.



module tb_wb_pair;
  import tb_pkg::*;

  localparam int AW     = 10;
  localparam int DEPTH  = 1 << AW;
  localparam int RD_LAT = 2;

  logic          clk = 1'b0;
  logic          rst;
  logic          we;
  logic [AW-1:0] waddr;
  logic [63:0]   wdata;
  logic          active;
  logic [AW-1:0] raddr;
  logic [63:0]   rdata;

  logic [63:0] ref_mem [0:1][0:DEPTH-1];

  always #5 clk = ~clk;

  wb_pair #(.AW(AW)) dut (.*);

  task automatic write_word(
    input logic [AW-1:0] addr,
    input logic [63:0] data
  );
    @(negedge clk);
    we    = 1'b1;
    waddr = addr;
    wdata = data;

    @(posedge clk);
    if (active == 1'b0)
      ref_mem[1][addr] = data;
    else
      ref_mem[0][addr] = data;

    @(negedge clk);
    we = 1'b0;
  endtask

  task automatic read_word(
    input logic [AW-1:0] addr,
    input logic [63:0] expected
  );
    @(negedge clk);
    raddr = addr;

    repeat (RD_LAT) @(posedge clk);
    #1;

    check(
      $sformatf("read address %0d", addr),
      {{(VW-64){1'b0}}, rdata},
      {{(VW-64){1'b0}}, expected}
    );
  endtask

  task automatic flip_active();
    @(negedge clk);
    active = ~active;
    @(posedge clk);
    #1;
  endtask

  // ------------------------------------------------------------
  // TEST 1: Fill inactive bank, flip, read every address.
  // ------------------------------------------------------------

  task automatic test_fill_flip_read();
    logic [63:0] pattern;

    $display("TEST 1: fill, flip, read");

    active = 1'b0;

    for (int i = 0; i < DEPTH; i++) begin
      pattern = 64'h1234_0000_0000_0000 | 64'(i);
      write_word(AW'(i), pattern);
    end

    cover_hit("write_address_zero");
    cover_hit("write_address_max");

    flip_active();

    for (int i = 0; i < DEPTH; i++) begin
      pattern = 64'h1234_0000_0000_0000 | 64'(i);
      read_word(AW'(i), pattern);
    end

    cover_hit("read_address_zero");
    cover_hit("read_address_max");
  endtask

  // ------------------------------------------------------------
  // TEST 2: Read active bank while writing inactive bank.
  // ------------------------------------------------------------

  task automatic test_write_idle_while_reading();
    logic [63:0] old_pattern;
    logic [63:0] new_pattern;

    $display("TEST 2: write idle bank while reading active bank");

    old_pattern = 64'hAAAA_BBBB_CCCC_DDDD;
    new_pattern = 64'h1111_2222_3333_4444;

    flip_active();
    write_word(10'd0, old_pattern);
    flip_active();

    @(negedge clk);
    raddr = 10'd0;
    we    = 1'b1;
    waddr = 10'd0;
    wdata = new_pattern;

    @(posedge clk);
    ref_mem[0][0] = new_pattern;
    #1;

    @(negedge clk);
    we = 1'b0;

    repeat (RD_LAT-1) @(posedge clk);
    #1;

    check(
      "active bank unaffected by inactive write",
      {{(VW-64){1'b0}}, rdata},
      {{(VW-64){1'b0}}, old_pattern}
    );

    cover_hit("simultaneous_read_write");
  endtask

  // ------------------------------------------------------------
  // TEST 3: Consecutive read addresses.
  // ------------------------------------------------------------


task automatic test_read_latency();
  logic [63:0] previous_expected;
  logic        previous_valid;

  $display("TEST 3: consecutive read latency");

  previous_valid = 1'b0;
  previous_expected = '0;

  for (int i = 0; i < DEPTH; i++) begin

    @(negedge clk);

    // Present a new address to the DUT.
    raddr = AW'(i);

    // Get the expected data from the behavioral reference memory.
    previous_expected = ref_mem[active][i];

    @(posedge clk);
    #1;

    // Check the preceding address after the pipeline advances.
    if (previous_valid) begin
      check(
        $sformatf("latency check address %0d", i-1),
        {{(VW-64){1'b0}}, rdata},
        {{(VW-64){1'b0}}, ref_mem[active][i-1]}
      );
    end

    previous_valid = 1'b1;
  end

  // Drain the final read.
  @(posedge clk);
  #1;

  check(
    "final consecutive read",
    {{(VW-64){1'b0}}, rdata},
    {{(VW-64){1'b0}}, previous_expected}
  );

  cover_hit("consecutive_reads");
endtask


  // ------------------------------------------------------------
  // TEST 4: Distinct patterns in both memory halves.
  // ------------------------------------------------------------

  task automatic test_both_halves();
    logic [63:0] p0;
    logic [63:0] p1;

    $display("TEST 4: both memory halves");

    for (int i = 0; i < DEPTH; i++) begin
      p0 = 64'h0F0F_0000_0000_0000 | 64'(i);
      write_word(AW'(i), p0);
    end

    flip_active();

    for (int i = 0; i < DEPTH; i++) begin
      p1 = 64'hF0F0_0000_0000_0000 | 64'(i);
      write_word(AW'(i), p1);
    end

    flip_active();

    for (int i = 0; i < DEPTH; i++) begin
      p1 = 64'hF0F0_0000_0000_0000 | 64'(i);
      read_word(AW'(i), p1);
    end

    flip_active();

    for (int i = 0; i < DEPTH; i++) begin
      p0 = 64'h0F0F_0000_0000_0000 | 64'(i);
      read_word(AW'(i), p0);
    end

    cover_hit("both_banks_verified");
  endtask

  // ------------------------------------------------------------
  // TEST 5: Reset during writes.
  // ------------------------------------------------------------

  task automatic test_reset_midway();
    logic [63:0] pattern;

    $display("TEST 5: reset during writes");

    for (int i = 0; i < 20; i++) begin
      pattern = 64'h5555_0000_0000_0000 | 64'(i);
      write_word(AW'(i), pattern);
    end

    @(negedge clk);
    rst = 1'b1;
    we  = 1'b0;

    @(posedge clk);
    #1;

    @(negedge clk);
    rst = 1'b0;

    for (int i = 20; i < DEPTH; i++) begin
      pattern = 64'h5555_0000_0000_0000 | 64'(i);
      write_word(AW'(i), pattern);
    end

    flip_active();

    for (int i = 0; i < DEPTH; i++) begin
      pattern = 64'h5555_0000_0000_0000 | 64'(i);
      read_word(AW'(i), pattern);
    end

    cover_hit("reset_during_writes");
  endtask

  // ------------------------------------------------------------
  // TEST 6: Randomized test.
  // ------------------------------------------------------------

  task automatic test_random();
    logic [63:0] expected;
    logic [63:0] previous_expected;
    logic        previous_valid;

    logic [AW-1:0] random_addr;
    logic [63:0] random_data;
    int unsigned random_value;

    $display("TEST 6: randomized test");

    previous_valid = 1'b0;
    previous_expected = '0;

    for (int i = 0; i < 50000; i++) begin

      @(negedge clk);

      random_value = $urandom;
      random_addr = AW'(random_value % DEPTH);
      random_data = {$urandom, $urandom};

      raddr = random_addr;

      we    = ($urandom_range(0, 1) == 1);
      waddr = random_addr;
      wdata = random_data;

      @(posedge clk);

      if (we) begin
        if (active == 1'b0)
          ref_mem[1][waddr] = wdata;
        else
          ref_mem[0][waddr] = wdata;
      end

      expected = ref_mem[active][random_addr];

      #1;

      if (previous_valid) begin
        check_known(
          "random read output",
          {{(VW-64){1'b0}}, rdata},
          64
        );

        check(
          $sformatf("random cycle %0d", i-1),
          {{(VW-64){1'b0}}, rdata},
          {{(VW-64){1'b0}}, previous_expected}
        );
      end

      previous_expected = expected;
      previous_valid = 1'b1;

      if ((i % 1000) == 999) begin
        @(negedge clk);
        we = 1'b0;

        repeat (RD_LAT) @(posedge clk);
        #1;

        @(negedge clk);
        active = ~active;

        @(posedge clk);
        #1;

        previous_valid = 1'b0;
        cover_hit("random_bank_flip");
      end
    end

    @(posedge clk);
    #1;

    cover_hit("random_operations");
  endtask

  // ------------------------------------------------------------
  // MAIN
  // ------------------------------------------------------------

  initial begin
    rst    = 1'b0;
    we     = 1'b0;
    waddr  = '0;
    wdata  = '0;
    active = 1'b0;
    raddr  = '0;

    for (int b = 0; b < 2; b++) begin
      for (int i = 0; i < DEPTH; i++) begin
        ref_mem[b][i] = '0;
      end
    end

    cover_declare("write_address_zero");
    cover_declare("write_address_max");
    cover_declare("read_address_zero");
    cover_declare("read_address_max");
    cover_declare("simultaneous_read_write");
    cover_declare("consecutive_reads");
    cover_declare("both_banks_verified");
    cover_declare("reset_during_writes");
    cover_declare("random_operations");
    cover_declare("random_bank_flip");

    void'(get_seed());

    test_fill_flip_read();
    test_write_idle_while_reading();
    test_read_latency();
    test_both_halves();
    test_reset_midway();
    test_random();

    finish_pass();
  end

endmodule
