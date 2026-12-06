package dev.tally;

class MoneyExamples {
    // ruleid: no-floating-point-money
    double amount;
    // ruleid: no-floating-point-money
    Float balance;
    // ok: no-floating-point-money
    long cents;

    void transfer(
            // ruleid: no-floating-point-money
            float amount) {
        // ruleid: no-floating-point-money
        Double total = 0.1;
        // ok: no-floating-point-money
        long balance = 10;
    }
}
