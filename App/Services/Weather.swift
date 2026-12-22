import CoreLocation
import Foundation
import OSLog
import Ontology
import WeatherKit

private let log = Logger.service("weather")

final class WeatherService: Service {
    static let shared = WeatherService()

    private let weatherService = WeatherKit.WeatherService.shared

    /// The attribution that WeatherKit requires, given once for a list of forecasts.
    ///
    /// Ontology includes it only in a forecast that is the root value,
    /// so a list of forecasts carries it on the enclosing document.
    private static let attribution: [String: Value] = [
        "provider": "Apple Weather",
        "attribution": "Weather data provided by Apple Weather",
        "attributionLink": "https://weatherkit.apple.com/legal-attribution.html",
    ]

    var tools: [Tool] {
        Tool(
            name: "weather_current",
            description:
                "Get current weather for a location",
            inputSchema: .object(
                properties: [
                    "latitude": .latitude,
                    "longitude": .longitude,
                ],
                required: ["latitude", "longitude"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Get Current Weather",
                readOnlyHint: true,
                openWorldHint: true
            )
        ) { arguments in
            let coordinate = try arguments.coordinate()

            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            let currentWeather = try await self.weatherService.weather(
                for: location,
                including: .current
            )

            return WeatherConditions(currentWeather)
        }

        Tool(
            name: "weather_daily",
            description: "Get daily weather forecast for a location",
            inputSchema: .object(
                properties: [
                    "latitude": .latitude,
                    "longitude": .longitude,
                    "days": .integer(
                        description: "Number of forecast days (max 10)",
                        default: 7,
                        minimum: 1,
                        maximum: 10
                    ),
                ],
                required: ["latitude", "longitude"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Get Daily Forecast",
                readOnlyHint: true,
                openWorldHint: true
            )
        ) { arguments in
            let coordinate = try arguments.coordinate()

            var days: Int = 7
            if case let .int(daysRequested) = arguments["days"] {
                days = daysRequested
            } else if case let .double(daysRequested) = arguments["days"] {
                days = Int(daysRequested.clamped(to: 1 ... 10))
            }
            days = days.clamped(to: 1 ... 10)

            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            let dailyForecast = try await self.weatherService.weather(
                for: location,
                including: .daily
            )

            return JSONLDGraph(
                dailyForecast.prefix(days).map { WeatherForecast($0) },
                properties: Self.attribution
            )
        }

        Tool(
            name: "weather_hourly",
            description: "Get hourly weather forecast for a location",
            inputSchema: .object(
                properties: [
                    "latitude": .latitude,
                    "longitude": .longitude,
                    "hours": .integer(
                        description: "Number of hours to forecast",
                        default: 24,
                        minimum: 1,
                        maximum: 240
                    ),
                ],
                required: ["latitude", "longitude"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Get Hourly Forecast",
                readOnlyHint: true,
                openWorldHint: true
            )
        ) { arguments in
            let coordinate = try arguments.coordinate()

            let hours: Int
            switch arguments["hours"] {
            case let .int(hoursRequested):
                hours = min(240, max(1, hoursRequested))
            case let .double(hoursRequested):
                hours = Int(min(240, max(1, hoursRequested)))
            default:
                hours = 24
            }

            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            let hourlyForecasts = try await self.weatherService.weather(
                for: location,
                including: .hourly
            )

            return JSONLDGraph(
                hourlyForecasts.prefix(hours).map { WeatherForecast($0) },
                properties: Self.attribution
            )
        }

        Tool(
            name: "weather_minute",
            description: "Get minute-by-minute weather forecast for a location",
            inputSchema: .object(
                properties: [
                    "latitude": .latitude,
                    "longitude": .longitude,
                    "minutes": .integer(
                        description: "Number of minutes to forecast",
                        default: 60,
                        minimum: 1,
                        maximum: 120
                    ),
                ],
                required: ["latitude", "longitude"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Get Minute-by-Minute Forecast",
                readOnlyHint: true,
                openWorldHint: true
            )
        ) { arguments in
            let coordinate = try arguments.coordinate()

            var minutes: Int = 60
            if case let .int(minutesRequested) = arguments["minutes"] {
                minutes = minutesRequested
            } else if case let .double(minutesRequested) = arguments["minutes"] {
                minutes = Int(minutesRequested.clamped(to: 1 ... 120))
            }
            minutes = minutes.clamped(to: 1 ... 120)

            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            guard
                let minuteByMinuteForecast = try await self.weatherService.weather(
                    for: location,
                    including: .minute
                )
            else {
                throw NSError(
                    domain: "WeatherServiceError",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "No minute-by-minute forecast available"]
                )
            }

            return JSONLDGraph(
                minuteByMinuteForecast.prefix(minutes).map { WeatherForecast($0) },
                properties: Self.attribution
            )
        }
    }
}

extension Comparable {
    fileprivate func clamped(to range: ClosedRange<Self>) -> Self {
        return Swift.max(range.lowerBound, Swift.min(self, range.upperBound))
    }
}
