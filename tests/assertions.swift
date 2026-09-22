import Foundation
import IOKit.pwr_mgt
var result: Unmanaged<CFDictionary>?
if IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess, let result {
    let all = result.takeRetainedValue() as NSDictionary
    print(all[NSNumber(value: Int32(CommandLine.arguments[1])!)] ?? "no assertions")
}
