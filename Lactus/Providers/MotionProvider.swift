import CoreMotion
import Foundation
import Observation

/// Pohybové senzory a barometr. Akcelerometr, gyroskop, magnetometr a náklon souhlas nepotřebují.
/// Krokoměr, aktivita, absolutní výška a od iOS 17.4 i barometr spadají pod „Pohyb a fitness“,
/// které se žádá až tlačítkem.
@Observable @MainActor
final class MotionProvider: SensorProvider {
    let id = "motion"
    let title = "Pohyb a tlak"
    let systemImage = "gyroscope"
    private(set) var metrics: [Metric] = []
    private(set) var series: [MetricSeries] = []

    private let motion = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let pedometer = CMPedometer()
    private let activityManager = CMMotionActivityManager()
    private var timer: Timer?

    private var pressureKPa: Double?
    private var relativeAltitude: Double?
    private var absoluteAltitude: CMAbsoluteAltitudeData?
    private var altimeterStarted = false
    private var altimeterError: String?
    private var pedometerData: CMPedometerData?
    private var pedometerError: String?
    private var activity: CMMotionActivity?
    private var fitnessStarted = false

    private var pressureHistory: [Sample] = []
    private var accelHistory: [Sample] = []

    var actions: [MetricAction] {
        let status = CMPedometer.authorizationStatus()
        guard !fitnessStarted, status == .notDetermined else { return [] }
        return [MetricAction(id: "fitness", title: "Povolit Pohyb a fitness (kroky, aktivita, barometr, výška)",
                             systemImage: "figure.walk", kind: .button { [weak self] in self?.startFitness() })]
    }

    func start() {
        // Surové senzory čteme tahem v časovači (pull model). Žádné callbacky na hlavní frontě
        // 40× za sekundu; CoreMotion si poslední vzorek drží sám.
        if motion.isAccelerometerAvailable {
            motion.accelerometerUpdateInterval = 0.1
            motion.startAccelerometerUpdates()
        }
        if motion.isGyroAvailable {
            motion.gyroUpdateInterval = 0.1
            motion.startGyroUpdates()
        }
        if motion.isMagnetometerAvailable {
            motion.magnetometerUpdateInterval = 0.1
            motion.startMagnetometerUpdates()
        }
        if motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = 0.1
            let frames = CMMotionManager.availableAttitudeReferenceFrames()
            let frame: CMAttitudeReferenceFrame = frames.contains(.xMagneticNorthZVertical)
                ? .xMagneticNorthZVertical : .xArbitraryCorrectedZVertical
            motion.startDeviceMotionUpdates(using: frame)
        }
        // Barometr i krokoměr stojí od iOS 17.4 na souhlasu Pohyb a fitness.
        // Bez souhlasu je nespouštíme, aby iOS nezobrazil dialog sám od sebe hned po startu.
        if CMPedometer.authorizationStatus() == .authorized {
            startFitness()
        }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        motion.stopAccelerometerUpdates()
        motion.stopGyroUpdates()
        motion.stopMagnetometerUpdates()
        motion.stopDeviceMotionUpdates()
        stopAltimeter()
        if fitnessStarted {
            pedometer.stopUpdates()
            activityManager.stopActivityUpdates()
            fitnessStarted = false
        }
        timer?.invalidate()
        timer = nil
    }

    private func startFitness() {
        guard !fitnessStarted else { return }
        fitnessStarted = true
        // Krokoměr a aktivita vyvolají dialog, pokud souhlas ještě není. Barometr se spustí,
        // až ho refresh() uvidí udělený.
        if CMPedometer.isStepCountingAvailable() {
            let startOfDay = Calendar.current.startOfDay(for: Date())
            pedometer.startUpdates(from: startOfDay) { [weak self] data, error in
                Task { @MainActor [weak self] in
                    self?.pedometerData = data
                    self?.pedometerError = error?.localizedDescription
                }
            }
        }
        if CMMotionActivityManager.isActivityAvailable() {
            activityManager.startActivityUpdates(to: .main) { [weak self] activity in
                MainActor.assumeIsolated { self?.activity = activity }
            }
        }
        startAltimeterIfAuthorized()
    }

    private func startAltimeterIfAuthorized() {
        guard !altimeterStarted, CMAltimeter.authorizationStatus() == .authorized else { return }
        altimeterStarted = true
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, error in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let data {
                        self.pressureKPa = data.pressure.doubleValue
                        self.relativeAltitude = data.relativeAltitude.doubleValue
                        self.altimeterError = nil
                    } else if let error {
                        self.altimeterError = error.localizedDescription
                    }
                }
            }
        }
        if CMAltimeter.isAbsoluteAltitudeAvailable() {
            altimeter.startAbsoluteAltitudeUpdates(to: .main) { [weak self] data, _ in
                MainActor.assumeIsolated { self?.absoluteAltitude = data }
            }
        }
    }

    private func stopAltimeter() {
        guard altimeterStarted else { return }
        altimeter.stopRelativeAltitudeUpdates()
        altimeter.stopAbsoluteAltitudeUpdates()
        altimeterStarted = false
        relativeAltitude = nil
    }

    // MARK: - Metriky

    private func refresh() {
        let now = Date()
        var m: [Metric] = []
        // Souhlas mohl přijít mezitím (dialog po tlačítku), barometr pak spustíme hned.
        if fitnessStarted { startAltimeterIfAuthorized() }

        // Surové senzory
        if motion.isAccelerometerAvailable {
            if let a = motion.accelerometerData?.acceleration {
                let magnitude = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
                accelHistory.append(Sample(date: now, value: magnitude))
                trim(&accelHistory)
                m.append(.available("accel", "Akcelerometr", Fmt.xyz(a.x, a.y, a.z, 3) + " g",
                                    source: "CMMotionManager.accelerometerData",
                                    info: "Zrychlení v násobcích g (1 g ≈ 9,81 m/s²), včetně gravitace. Senzor běží 10× za sekundu, Lactus čte poslední vzorek 5× za sekundu. Víc než asi 100 Hz iOS aplikacím na iPhonu nedá."))
                m.append(.derived("accelmag", "Celkové zrychlení", Fmt.num(magnitude, 3) + " g",
                                  note: "√(x² + y² + z²); v klidu ≈ 1 g"))
            }
        } else {
            m.append(.unsupported("accel", "Akcelerometr", "Zařízení nehlásí akcelerometr."))
        }

        if motion.isGyroAvailable {
            if let g = motion.gyroData?.rotationRate {
                m.append(.available("gyro", "Gyroskop",
                                    Fmt.xyz(Fmt.degrees(g.x), Fmt.degrees(g.y), Fmt.degrees(g.z), 1) + " °/s",
                                    source: "CMMotionManager.gyroData (rad/s → °/s)",
                                    info: "Surová rychlost otáčení. iOS ji dává v radiánech za sekundu, Lactus převádí na stupně. Surová data mají malý posun (bias); očištěnou rotaci dává fúze senzorů níže."))
            }
        } else {
            m.append(.unsupported("gyro", "Gyroskop", "Zařízení nehlásí gyroskop."))
        }

        if motion.isMagnetometerAvailable {
            if let f = motion.magnetometerData?.magneticField {
                let total = (f.x * f.x + f.y * f.y + f.z * f.z).squareRoot()
                m.append(.available("mag", "Magnetometr (surový)", Fmt.xyz(f.x, f.y, f.z, 1) + " µT",
                                    source: "CMMotionManager.magnetometerData",
                                    info: "Surová hodnota obsahuje i magnetické pole samotného telefonu (reproduktory, magnety MagSafe). Proto bývá výrazně vyšší než pole Země. Kalibrovanou hodnotu dává řádek Magnetické pole (kalibrované)."))
                m.append(.derived("magtotal", "Celkové magnetické pole", Fmt.num(total, 1) + " µT",
                                  note: "Velikost vektoru ze surových dat; zemské pole je zhruba 25–65 µT"))
            }
        } else {
            m.append(.unsupported("mag", "Magnetometr", "Zařízení nehlásí magnetometr."))
        }

        // Fúze senzorů
        if motion.isDeviceMotionAvailable {
            if let d = motion.deviceMotion {
                let att = d.attitude
                m.append(.available("attitude", "Náklon (roll / pitch / yaw)",
                                    "\(Fmt.num(Fmt.degrees(att.roll), 1))° / \(Fmt.num(Fmt.degrees(att.pitch), 1))° / \(Fmt.num(Fmt.degrees(att.yaw), 1))°",
                                    source: "CMDeviceMotion.attitude",
                                    info: "Výsledek fúze akcelerometru, gyroskopu a magnetometru, kterou počítá iOS. Yaw se měří od magnetického severu, pokud ho telefon určí; jinak od libovolného směru na začátku měření."))
                m.append(.available("gravity", "Gravitace", Fmt.xyz(d.gravity.x, d.gravity.y, d.gravity.z, 2) + " g",
                                    source: "CMDeviceMotion.gravity"))
                let u = d.userAcceleration
                m.append(.available("useraccel", "Zrychlení uživatele", Fmt.xyz(u.x, u.y, u.z, 3) + " g",
                                    source: "CMDeviceMotion.userAcceleration",
                                    info: "Zrychlení bez gravitace, tedy jen to, čím telefonem hýbete. V klidu blízko nuly."))
                if d.heading >= 0 {
                    m.append(.available("heading", "Směr (kompas ze senzorů)", Fmt.num(d.heading, 0) + "°",
                                        source: "CMDeviceMotion.heading",
                                        info: "Úhel od magnetického severu bez souhlasu s polohou. Skutečný (zeměpisný) sever by potřeboval polohu, ten ukazuje sekce Poloha."))
                }
                m.append(.available("calmag", "Magnetické pole (kalibrované)",
                                    Fmt.xyz(d.magneticField.field.x, d.magneticField.field.y, d.magneticField.field.z, 1)
                                        + " µT · " + accuracyText(d.magneticField.accuracy),
                                    source: "CMDeviceMotion.magneticField",
                                    info: "Pole očištěné o vliv telefonu. Když je přesnost nízká, pomůže pohnout telefonem do osmičky."))
                m.append(.available("sensorloc", "Umístění senzorů", sensorLocationText(d.sensorLocation),
                                    source: "CMDeviceMotion.sensorLocation"))
            }
        } else {
            m.append(.unsupported("devmotion", "Fúze senzorů", "CMDeviceMotion není k dispozici."))
        }

        let auth = CMPedometer.authorizationStatus()

        // Barometr (od iOS 17.4 pod souhlasem Pohyb a fitness)
        if CMAltimeter.isRelativeAltitudeAvailable() {
            if let p = pressureKPa {
                pressureHistory.append(Sample(date: now, value: p * 10))
                trim(&pressureHistory)
                m.append(.available("pressure", "Atmosférický tlak", Fmt.num(p * 10, 2) + " hPa",
                                    source: "CMAltitudeData.pressure (kPa → hPa)", access: .consent(.motion),
                                    info: "Tlak naměřený v telefonu, ne přepočtený na hladinu moře jako v předpovědi počasí. Ve 300 m nad mořem proto bývá zhruba o 35 hPa nižší než hodnota v předpovědi. Od iOS 17.4 ho iOS pustí jen se souhlasem Pohyb a fitness."))
            }
            if let r = relativeAltitude {
                m.append(.available("relalt", "Relativní výška od začátku měření", Fmt.signed(r, 2) + " m",
                                    source: "CMAltitudeData.relativeAltitude", access: .consent(.motion),
                                    info: "Změna výšky odvozená z tlaku, počítaná od chvíle, kdy se měření spustilo. Po každé pauze začíná znovu od nuly. Na změnu počasí reaguje stejně jako na schody."))
            }
            if pressureKPa == nil {
                if let err = altimeterError {
                    m.append(.permission("baro", "Atmosférický tlak a relativní výška", err, consent: .motion))
                } else if !altimeterStarted {
                    m.append(.permission("baro", "Atmosférický tlak a relativní výška", permissionReason(auth), consent: .motion,
                                         info: "Do iOS 17.3 šel barometr číst bez ptaní. Od iOS 17.4 ho Apple zařadil pod Pohyb a fitness."))
                }
            }
        } else {
            m.append(.unsupported("baro", "Barometr", "Zařízení nehlásí barometr."))
        }

        // Pohyb a fitness
        if CMAltimeter.isAbsoluteAltitudeAvailable() {
            if let a = absoluteAltitude {
                m.append(.available("absalt", "Absolutní výška",
                                    Fmt.num(a.altitude, 1) + " m " + Fmt.plusMinus(a.accuracy, 1, unit: "m")
                                        + " (přesnost měření \(Fmt.num(a.precision, 1)) m)",
                                    source: "CMAbsoluteAltitudeData", access: .consent(.motion),
                                    info: "iOS ji skládá z barometru a polohy. Přesnost (±) říká, jak daleko může být od skutečné výšky; přesnost měření říká, jak jemně rozliší změnu."))
            } else if !altimeterStarted {
                m.append(.permission("absalt", "Absolutní výška", permissionReason(auth), consent: .motion))
            }
        } else {
            m.append(.unsupported("absalt", "Absolutní výška", "Zařízení ji nehlásí (vyžaduje iPhone 12 a novější)."))
        }

        if CMPedometer.isStepCountingAvailable() {
            if let p = pedometerData {
                m.append(.available("steps", "Kroky dnes", p.numberOfSteps.stringValue, source: "CMPedometer",
                                    access: .consent(.motion),
                                    info: "iOS počítá kroky pořád, i když Lactus neběží. Lactus jen přečte dnešní součet od půlnoci a nic neukládá. Kroky z Apple Watch tu nejsou, ty jsou ve Zdraví."))
                if let dist = p.distance {
                    m.append(.available("distance", "Vzdálenost dnes", Fmt.num(dist.doubleValue / 1000, 2) + " km",
                                        source: "CMPedometerData.distance", access: .consent(.motion),
                                        info: "Odhad iOS z počtu kroků a délky kroku, ne měření přes GPS."))
                }
                if let up = p.floorsAscended, let down = p.floorsDescended {
                    m.append(.available("floors", "Patra nahoru / dolů", "\(up) / \(down)",
                                        source: "CMPedometerData.floorsAscended", access: .consent(.motion),
                                        info: "Jedno patro je pro iOS zhruba 3 m stoupání pěšky. Výtah se nepočítá."))
                }
                if let pace = p.currentPace, pace.doubleValue > 0 {
                    m.append(.available("pace", "Aktuální tempo", paceText(secondsPerMeter: pace.doubleValue),
                                        source: "CMPedometerData.currentPace (s/m → min/km)", access: .consent(.motion),
                                        info: "iOS dává tempo v sekundách na metr, Lactus ho převádí na minuty na kilometr. Objeví se jen při chůzi nebo běhu."))
                }
                if let cadence = p.currentCadence {
                    m.append(.available("cadence", "Kadence", Fmt.num(cadence.doubleValue * 60, 0) + " kroků/min",
                                        source: "CMPedometerData.currentCadence (kroky/s → kroky/min)", access: .consent(.motion)))
                }
            } else if let err = pedometerError {
                m.append(.permission("steps", "Krokoměr", err, consent: .motion))
            } else if !fitnessStarted {
                m.append(.permission("steps", "Krokoměr", permissionReason(auth), consent: .motion))
            }
        } else {
            m.append(.unsupported("steps", "Krokoměr", "Zařízení nehlásí počítání kroků."))
        }

        if CMMotionActivityManager.isActivityAvailable() {
            if let a = activity {
                m.append(.available("activity", "Aktivita", activityText(a), source: "CMMotionActivityManager",
                                    access: .consent(.motion),
                                    info: "Odhad iOS z pohybu telefonu, ne přímé měření. Přichází se zpožděním několika sekund a jistota říká, jak moc si je systém jistý."))
            } else if !fitnessStarted {
                m.append(.permission("activity", "Aktivita", permissionReason(auth), consent: .motion))
            }
        }

        m += [
            .unavailable("sensortemp", "Teplota senzorů", "Bez veřejného API."),
            .unavailable("sensorvendor", "Výrobce a model senzorů", "Bez veřejného API; iOS je skrývá za CoreMotion."),
            .unavailable("rawadc", "Surová ADC data", "CoreMotion dává už přepočtené fyzikální jednotky."),
            .unavailable("hz", "Vzorkování nad 100 Hz",
                         "Pro iPhone Apple žádnou podporovanou cestu nemá. Vyšší frekvence (CMBatchedSensorManager) jsou jen na Apple Watch."),
        ]

        metrics = m
        series = [
            MetricSeries(id: "accel", name: "Celkové zrychlení", unit: "g", samples: accelHistory),
            MetricSeries(id: "pressure", name: "Tlak", unit: "hPa", samples: pressureHistory),
        ].filter { !$0.samples.isEmpty }
    }

    private func paceText(secondsPerMeter: Double) -> String {
        let secondsPerKm = Int((secondsPerMeter * 1000).rounded())
        return String(format: "%d:%02d min/km", secondsPerKm / 60, secondsPerKm % 60)
    }

    private func trim(_ samples: inout [Sample]) {
        if samples.count > 300 { samples.removeFirst(samples.count - 300) }
    }

    private func permissionReason(_ status: CMAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "Vyžaduje souhlas „Pohyb a fitness“ (tlačítko níže)."
        case .denied: return "Souhlas odepřen; povolit lze v Nastavení › Soukromí › Pohyb a fitness."
        case .restricted: return "Omezeno správou zařízení."
        case .authorized: return "Spouští se…"
        @unknown default: return "Neznámý stav oprávnění."
        }
    }

    private func accuracyText(_ a: CMMagneticFieldCalibrationAccuracy) -> String {
        switch a {
        case .uncalibrated: return "nekalibrováno"
        case .low: return "nízká přesnost"
        case .medium: return "střední přesnost"
        case .high: return "vysoká přesnost"
        @unknown default: return "?"
        }
    }

    private func sensorLocationText(_ l: CMDeviceMotion.SensorLocation) -> String {
        switch l {
        case .default: return "Telefon"
        case .headphoneLeft: return "Levé sluchátko"
        case .headphoneRight: return "Pravé sluchátko"
        @unknown default: return "Neznámé"
        }
    }

    private func activityText(_ a: CMMotionActivity) -> String {
        var parts: [String] = []
        if a.stationary { parts.append("V klidu") }
        if a.walking { parts.append("Chůze") }
        if a.running { parts.append("Běh") }
        if a.cycling { parts.append("Kolo") }
        if a.automotive { parts.append("Vozidlo") }
        if a.unknown || parts.isEmpty { parts.append("Neznámá") }
        let confidence: String
        switch a.confidence {
        case .low: confidence = "nízká jistota"
        case .medium: confidence = "střední jistota"
        case .high: confidence = "vysoká jistota"
        @unknown default: confidence = "?"
        }
        return parts.joined(separator: ", ") + " · " + confidence
    }
}
