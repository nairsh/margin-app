// Mach memory numbers (Apple's CoreGraphics re-exports Darwin). No Linux version: they crash rather than report a wrong figure.
public typealias natural_t = UInt32
public typealias integer_t = Int32
public typealias mach_msg_type_number_t = UInt32
public typealias task_flavor_t = UInt32
public typealias kern_return_t = Int32
public let KERN_SUCCESS: kern_return_t = 0
public let TASK_VM_INFO: Int32 = 22
public let mach_task_self_: UInt32 = 0
public struct task_vm_info_data_t { public var phys_footprint: UInt64 = 0, compressed: UInt64 = 0; public init() {} }
public struct malloc_statistics_t { public var size_in_use = 0; public init() {} }
public func task_info(_ t: UInt32, _ f: task_flavor_t, _ i: UnsafeMutablePointer<integer_t>?, _ c: UnsafeMutablePointer<mach_msg_type_number_t>?) -> kern_return_t { appleOnly() }
public func malloc_zone_statistics(_ z: OpaquePointer?, _ s: UnsafeMutablePointer<malloc_statistics_t>?) { appleOnly() }
