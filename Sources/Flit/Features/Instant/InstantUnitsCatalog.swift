extension InstantUnits {
  enum Dimension { case length, area, mass, volume, temperature, time, speed, storage, rate }

  struct Unit: Sendable {
    let dimension: Dimension
    let symbol: String
    let scale: Double
    let origin: Double
    let suggestions: [String]
  }

  static let units: [String: Unit] = {
    var table = [String: Unit]()
    func add(_ dimension: Dimension, _ symbol: String, _ scale: Double, _ aliases: String,
             _ suggestions: String, origin: Double = 0) {
      let unit = Unit(dimension: dimension, symbol: symbol, scale: scale, origin: origin,
                      suggestions: suggestions.split(separator: " ").map(String.init))
      table[symbol] = unit
      for name in aliases.split(separator: "|") { table[String(name)] = unit }
    }

    add(.length, "μm", 1e-6, "um|微米|micron|microns", "mm m")
    add(.length, "mm", 0.001, "毫米|millimeter|millimeters|millimetre|millimetres", "cm m in")
    add(.length, "cm", 0.01, "厘米|公分|centimeter|centimeters|centimetre|centimetres", "m in mm")
    add(.length, "m", 1, "米|公尺|meter|meters|metre|metres", "cm ft km")
    add(.length, "km", 1000, "公里|千米|kilometer|kilometers|kilometre|kilometres", "m mi")
    add(.length, "in", 0.0254, "英寸|inch|inches", "cm mm ft")
    add(.length, "ft", 0.3048, "英尺|foot|feet", "m cm in")
    add(.length, "yd", 0.9144, "码|yard|yards", "m ft")
    add(.length, "mi", 1609.344, "英里|mile|miles", "km m")
    add(.length, "nmi", 1852, "海里|nautical mile|nautical miles", "km mi")

    add(.area, "mm²", 1e-6, "mm2|mm^2|平方毫米|sq mm", "cm² m²")
    add(.area, "cm²", 0.0001, "cm2|cm^2|平方厘米|sq cm", "m² in²")
    add(.area, "m²", 1, "m2|m^2|平方米|平米|㎡|sqm|sq m|square meter|square meters", "ft² 亩 ha")
    add(.area, "km²", 1e6, "km2|km^2|平方公里|平方千米|sq km", "m² ha")
    add(.area, "ft²", 0.09290304, "ft2|ft^2|平方英尺|sqft|sq ft|square feet|square foot", "m²")
    add(.area, "in²", 0.00064516, "in2|in^2|平方英寸|sq in", "cm²")
    add(.area, "ha", 10000, "公顷|hectare|hectares", "m² 亩 ac")
    add(.area, "亩", 2000.0 / 3, "市亩", "m² ha")
    add(.area, "ac", 4046.8564224, "英亩|acre|acres", "m² ha")

    add(.mass, "mg", 1e-6, "毫克|milligram|milligrams", "g kg")
    add(.mass, "g", 0.001, "克|gram|grams", "kg oz")
    add(.mass, "kg", 1, "公斤|千克|kilogram|kilograms", "斤 lb g")
    add(.mass, "t", 1000, "吨|公吨|tonne|tonnes", "kg")
    add(.mass, "斤", 0.5, "市斤", "kg g lb")
    add(.mass, "两", 0.05, "市两", "g 斤")
    add(.mass, "lb", 0.45359237, "lbs|磅|pound|pounds", "kg g")
    add(.mass, "oz", 0.028349523125, "盎司|ounce|ounces", "g lb")

    add(.volume, "mL", 0.001, "ml|毫升|cc|cm³|cm3|立方厘米|milliliter|milliliters", "L m³")
    add(.volume, "L", 1, "l|升|公升|liter|liters|litre|litres", "mL gal m³")
    add(.volume, "m³", 1000, "m3|m^3|立方米|cubic meter|cubic meters", "L gal")
    add(.volume, "gal", 3.785411784, "美制加仑|加仑|gallon|gallons|US gal", "L mL")
    add(.volume, "fl oz", 0.0295735295625, "美制液盎司|液盎司|floz", "mL L")

    add(.temperature, "°C", 1, "℃|摄氏度|摄氏|celsius", "°F K")
    add(.temperature, "°F", 5.0 / 9, "℉|华氏度|华氏|fahrenheit", "°C K", origin: 32)
    add(.temperature, "K", 1, "开尔文|kelvin", "°C °F", origin: 273.15)

    add(.time, "ms", 0.001, "毫秒|millisecond|milliseconds", "s min")
    add(.time, "s", 1, "秒|秒钟|sec|secs|second|seconds", "min h ms")
    add(.time, "min", 60, "分钟|分|mins|minute|minutes", "h s d")
    add(.time, "h", 3600, "小时|时|hr|hrs|hour|hours", "min s d")
    add(.time, "d", 86400, "天|日|day|days", "h min wk")
    add(.time, "wk", 604800, "周|星期|week|weeks", "d h")

    add(.speed, "m/s", 1, "米/秒|米每秒|mps", "km/h mph")
    add(.speed, "km/h", 1 / 3.6, "公里/小时|千米/小时|公里每小时|千米每小时|kph|kmh", "m/s mph")
    add(.speed, "mph", 0.44704, "英里/小时|英里每小时|mi/h", "km/h m/s")
    add(.speed, "kn", 1852.0 / 3600, "节|knot|knots", "km/h m/s")

    // Bits are the base for both families. Symbol case carries meaning.
    for binary in [false, true] {
      let prefixes = binary ? ["", "Ki", "Mi", "Gi", "Ti", "Pi"] : ["", "k", "M", "G", "T", "P"]
      let names = binary ? ["", "kibi", "mebi", "gibi", "tebi", "pebi"] : ["", "kilo", "mega", "giga", "tera", "peta"]
      var factor = 1.0
      for (i, prefix) in prefixes.enumerated() {
        defer { factor *= binary ? 1024 : 1000 }
        if binary && i == 0 { continue }
        for bytes in [true, false] {
          let suffix = bytes ? "B" : "b"
          let word = bytes ? "byte" : "bit"
          let chinese = bytes ? "字节" : "比特"
          let scale = factor * (bytes ? 8 : 1)
          var aliases = [prefix + suffix, prefix + word, names[i] + word, names[i] + word + "s", prefix + chinese]
          if !binary {
            aliases.append(["", "千", "兆", "吉", "太", "拍"][i] + chinese)
            if i == 1 { aliases += ["K" + suffix, "K" + word] }
          }
          let next = prefixes[i == prefixes.count - 1 ? i - 1 : i + 1] + suffix
          let other = prefix + (bytes ? "b" : "B")
          let base = i == 0 ? (bytes ? "KiB" : "Kib") : suffix
          add(.storage, prefix + suffix, scale, aliases.joined(separator: "|"), "\(next) \(base) \(other)")
          let rates = aliases.flatMap { [$0 + "/s", $0 + "ps", $0 + "每秒", $0 + "/秒", $0 + " per second"] }
          add(.rate, prefix + suffix + "/s", scale, rates.joined(separator: "|"), "\(other)/s \(next)/s \(base)/s")
        }
      }
    }
    return table
  }()
}
