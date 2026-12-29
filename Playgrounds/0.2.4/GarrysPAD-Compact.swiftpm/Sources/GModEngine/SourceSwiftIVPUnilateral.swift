#if !canImport(PADIVP)
import Foundation

extension SourceSwiftDynamics {
    // IVP_Incr_L_U_Matrix. L contains elimination operations, U has a
    // unit diagonal. Retiring a contact downdates both factors, including
    // the historical PC vector-row rounding used for partial operations.
    private struct ContactLU {
        let stride: Int
        var n: Int
        var lower: [Double], upper: [Double]

        init(_ a: [Double], width: Int, active: Int) {
            stride = (width+3) & ~3
            n = active
            lower = .init(repeating:0,count:stride*(width+1))
            upper = lower
            for i in 0..<n {
                lower[i*stride+i] = 1
                for j in 0..<n { upper[i*stride+j] = a[i*width+j] }
            }
        }

        // Round the starting byte address down to a 16-byte boundary.
        // A trailing private guard row keeps these operations in bounds.
        private func span(_ start: Int) -> Range<Int> {
            let lo = start & ~1
            let lanes = (n-start+2*(start-lo)+3) & ~3
            return lo..<(lo+lanes)
        }
        private mutating func normalize(_ i: Int) -> Bool {
            let base = i*stride
            let d = upper[base+i]
            guard abs(d) > 1e-6 else { return false }
            for x in 0..<n { lower[base+x] /= d }
            for x in span(i+1) { upper[base+x] /= d }
            upper[base+i] = 1
            return true
        }
        private mutating func subtract(_ i: Int, _ j: Int, by d: Double, both: Bool) {
            if d == 0 { return }
            let a = i*stride, b = j*stride
            for k in 0..<n { lower[b+k] -= d*lower[a+k] }
            if both {
                for k in span(i+1) { upper[b+k] -= d*upper[a+k] }
                upper[b+i] = 0
            }
        }
        mutating func factor() -> Bool {
            for i in 0..<n {
                var pivot = i
                for j in ((i+1)..<n).reversed() where abs(upper[j*stride+i]) > abs(upper[pivot*stride+i]) {
                    pivot = j
                }
                if i != pivot {
                    for k in span(i) { upper.swapAt(i*stride+k,pivot*stride+k) }
                    for k in 0..<n { lower.swapAt(i*stride+k,pivot*stride+k) }
                }
                guard normalize(i) else { return false }
                for j in ((i+1)..<n).reversed() {
                    subtract(i,j,by:upper[j*stride+i],both:true)
                }
            }
            return true
        }
        func solve(_ input: [Double]) -> [Double] {
            var y = [Double](repeating:0,count:n)
            for i in (0..<n).reversed() {
                for j in 0..<n { y[i] += lower[i*stride+j]*input[j] }
                for j in (i+1)..<n { y[i] -= upper[i*stride+j]*y[j] }
            }
            return y
        }
        mutating func remove(_ i: Int) -> Bool {
            let last = n-1
            guard i != last else { n -= 1; return true }
            for k in 0..<n {
                lower.swapAt(k*stride+i,k*stride+last)
                upper.swapAt(k*stride+i,k*stride+last)
            }
            for k in ((i+1)..<last).reversed() {
                subtract(last,k,by:upper[k*stride+i],both:false)
                upper[k*stride+i] = 0
            }
            if !normalize(i) {
                subtract(last,i,by:-1,both:false)
                upper[i*stride+i] = 1
            }
            for k in i..<last { subtract(k,last,by:upper[last*stride+k],both:true) }
            let d = lower[last*stride+last]
            guard abs(d) > 1e-6 else { return false }
            for k in 0..<n { lower[last*stride+k] /= d }
            for k in (0..<last).reversed() {
                subtract(last,k,by:lower[k*stride+last],both:false)
            }
            n = last
            return true
        }
        mutating func add(_ column: [Double], diagonal: Double) -> Bool {
            for i in 0..<n {
                var s = 0.0
                for j in 0..<n { s += lower[i*stride+j]*column[j] }
                upper[i*stride+n] = s
                upper[n*stride+i] = column[i]
                lower[i*stride+n] = 0
                lower[n*stride+i] = 0
            }
            lower[n*stride+n] = 1
            upper[n*stride+n] = diagonal
            let last = n
            n += 1
            for k in 0..<last { subtract(k,last,by:upper[last*stride+k],both:true) }
            return normalize(last)
        }
    }

    enum ContactResult {
        case solved([Float])
        case noStep
        case refactor
    }

    // IVP_Linear_Constraint_Solver::startup_setup / solve_lc. A failed
    // direction search leaves the previous pressures intact. A singular
    // factorization instead permits a new solve from a cold active set.
    static func pivotContacts(_ matrix: [Double], _ rhs: [Double],
                              loaded: Int) -> ContactResult {
        let n = rhs.count
        let scale = (0..<n).reduce(0.0) { max($0,matrix[$1*n+$1]) }
        let norm = rhs.reduce(0.0) { max($0,abs($1)) }
        guard scale > 0, norm > 0 else { return .refactor }
        let a = matrix.map { $0/scale }, b = rhs.map { $0/norm }
        var lu = ContactLU(a,width:n,active:loaded)
        guard lu.factor() else { return .refactor }
        var order = Array(0..<n)
        var x = [Double](repeating:0,count:n)
        let epsilon = 1e-7
        while lu.n > 0 {
            let answer = lu.solve(order.prefix(lu.n).map { b[$0] })
            if let i = answer.lastIndex(where:{ $0 < 0 }) {
                order.swapAt(i,lu.n-1)
                guard lu.remove(i) else { return .refactor }
            } else {
                for i in 0..<lu.n { x[order[i]] = answer[i] }
                break
            }
        }
        func product(_ v: [Double], row: Int) -> Double {
            var r = 0.0
            for j in 0..<n { r += a[row*n+j]*v[j] }
            return r
        }
        var acc = (0..<n).map { product(x,row:$0)-b[$0] }
        for i in order.prefix(lu.n) { acc[i] = 0 }
        var next = lu.n
        for _ in 0..<(4*n+4) {
            let m = lu.n
            if next >= n {
                guard x.allSatisfy({ $0.isFinite && $0 >= -epsilon }) else { return .refactor }
                return .solved(x.map { Float(max(0,$0)*norm/scale) })
            }
            let j = order[next]
            if acc[j] >= -epsilon && x[j] <= epsilon { next += 1; continue }
            let d = lu.solve(order.prefix(m).map { -a[$0*n+j] })
            var change = [Double](repeating:0,count:n)
            change[j] = 1
            for i in 0..<m { change[order[i]] = d[i] }
            var accel = [Double](repeating:0,count:n)
            for i in order.dropFirst(m) { accel[i] = product(change,row:i) }
            var limit: Int?, step = Double.infinity
            if -acc[j] < accel[j]*10000 && accel[j] > 0 {
                limit = next
                step = -acc[j]/accel[j]
            }
            for i in 0..<m where d[i] < -epsilon {
                let s = -x[order[i]]/d[i]
                if s < step+epsilon { limit = i; step = s }
            }
            for i in m..<next where accel[order[i]] < -epsilon {
                let s = -acc[order[i]]/accel[order[i]]
                if s < step-epsilon { limit = i; step = s }
            }
            guard let k = limit else { return .noStep }
            guard step.isFinite && step <= 10000 else { return .refactor }
            for i in 0..<n {
                x[i] += max(0,step)*change[i]
                acc[i] += max(0,step)*accel[i]
            }
            let row = order[k]
            if k < m {
                x[row] = 0
                order.swapAt(k,m-1)
                guard lu.remove(k) else { return .refactor }
            } else {
                acc[row] = 0
                order.swapAt(k,m)
                if k == next { next += 1 }
                if next < n && !lu.add(order.prefix(m).map { a[row*n+$0] },diagonal:a[row*n+row]) {
                    return .refactor
                }
            }
        }
        return .refactor
    }
}
#endif
