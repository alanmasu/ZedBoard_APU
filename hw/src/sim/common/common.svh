`ifndef COMMON_SVH
`define COMMON_SVH
// Helpers shared by the testbenches of the project: checks and the result of
// each test. Included inside the module of a testbench.
//
// A testbench calls check() for every value it compares, test_end() after
// each test and test_report() at the end, which print:
//   Test #N: OK
//   Test #N: FAILED, <name> was <value>, expected <value>
//   Test #N: OK, warning: <message>, when the test called warn()
//   TEST PASSED, when every test passed (the line the template looks for)
//
// In the waves, testN is the number of the current test, and validating is
// high for 1 ns at the moment its result is decided; testN goes to the next
// test when validating falls.

int testN = 1;
logic validating = 1'b0;
int failed_tests = 0;
// What failed in the current test, printed on the line of its result
string failures = "";
// Warnings of the current test, printed on the line of its result
string warnings = "";

// Compares a value with the expected one: name is the signal or the memory
// word that was read, to know what to look at when they differ
function automatic void check(string name, logic [31:0] got, logic [31:0] expected);
    if (got !== expected) begin
        failures = {failures, $sformatf(", %s was 0x%08h, expected 0x%08h", name, got, expected)};
    end
endfunction

// Adds a warning to the line of the result of the current test
function automatic void warn(string message);
    warnings = {warnings, ", warning: ", message};
endfunction

// Ends the current test with its result, and goes to the next one
task automatic test_end();
    if (failures == "") begin
        $display("Test #%0d: OK%s", testN, warnings);
    end else begin
        $display("Test #%0d: FAILED%s%s", testN, failures, warnings);
        failed_tests++;
    end
    validating = 1'b1;
    #1ns;
    validating = 1'b0;
    failures = "";
    warnings = "";
    testN++;
endtask

// Prints the result of the whole testbench
function automatic void test_report();
    if (failed_tests == 0) begin
        $display("TEST PASSED");
    end else begin
        $display("TEST FAILED: %0d of %0d tests failed", failed_tests, testN - 1);
    end
endfunction

`endif // COMMON_SVH
