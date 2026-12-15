import Foundation

/// Identify our first-party clips by the entire public address, never by title alone.
enum PreviewFacts {
    private static let facts:[String:(String,String)] = [
        "https://attaiptv.com/samples/orbit.mp4":("An astronaut stands on a rocky ridge. A ringed planet rises above the mountains as warm light reaches an icy valley.","رائد فضاء على حافة صخرية قدّام كوكب تحيط به حلقات. ضوء دافئ بيوصل للوادي الجليدي بين الجبال."),
        "https://attaiptv.com/samples/match.mp4":("Under floodlights, a footballer in blue races after the ball. The rest of the players are closing in behind him.","لاعب كرة بالأزرق بيجري ورا الكورة تحت أضواء الاستاد، وباقي اللاعبين بيقربوا منه من الخلف."),
        "https://attaiptv.com/samples/dune.mp4":("A traveler walks along a dune at sunset. A trail of footprints curves through the orange sand.","مسافر بيمشي على قمة كثيب وقت الغروب. آثار خطواته بترسم طريق على الرمل البرتقالي."),
        "https://attaiptv.com/samples/neon.mp4":("A rain-soaked face fills the frame on a city street. Blue and pink neon signs reflect off the dark coat.","لقطة قريبة لوجه تحت المطر في شارع بالمدينة. أضواء النيون الأزرق والوردي بتنعكس على المعطف الغامق."),
        "https://attaiptv.com/samples/ocean.mp4":("A whale breaks through the cold water beneath the northern lights. The splash stands out against snow-covered mountains.","حوت بيقفز من المياه الباردة تحت الشفق القطبي، ورذاذ المياه بيبان على خلفية جبال مغطّاة بالثلج.")
    ]
    static func summary(_ item:Channel,ar:Bool) -> String? {
        guard AssetRights.download(item),let source = facts[item.url.absoluteString] else { return nil }
        return ar ? source.1:source.0
    }
}
