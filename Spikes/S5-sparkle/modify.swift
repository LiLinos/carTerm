// Control: an app that is not the target writes into the target's bundle (App Management).
import Foundation
let a = Bundle.main.infoDictionary!
let target = a["Target"] as! String, log = a["SpikeLog"] as! String
var out = ""
do { try "x".write(toFile: target + "/Contents/Resources/added.txt", atomically: false, encoding: .utf8); out = "write into other app: allowed" }
catch { out = "write into other app: \(error.localizedDescription)" }
try! out.write(toFile: log, atomically: false, encoding: .utf8)
