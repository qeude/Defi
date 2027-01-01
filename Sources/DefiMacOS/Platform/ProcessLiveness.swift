import Darwin

/// Drops what is kept by process once it quits, announced or not.
package func processIsRunning(_ processID: pid_t) -> Bool {
  processID > 0 && (kill(processID, 0) == 0 || errno == EPERM)
}
