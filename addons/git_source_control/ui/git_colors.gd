@tool
extends RefCounted
## VS Code-inspired colors, with darker equivalents for light editor themes.

const DARK_COLORS := {
	"added": Color("#73c991"),
	"modified": Color("#6ca5ff"),
	"deleted": Color("#f48771"),
	"untracked": Color("#73c991"),
	"staged": Color("#73c991"),
	"conflict": Color("#f48771"),
	"ignored": Color("#9a9eaa"),
}
const LIGHT_COLORS := {
	"added": Color("#267b43"),
	"modified": Color("#1769aa"),
	"deleted": Color("#c13f32"),
	"untracked": Color("#267b43"),
	"staged": Color("#267b43"),
	"conflict": Color("#c13f32"),
	"ignored": Color("#747b87"),
}


static func color_for(key: String, dark_theme: bool = true) -> Color:
	var palette := DARK_COLORS if dark_theme else LIGHT_COLORS
	return palette.get(key, palette["modified"])


static func for_status(status: Dictionary, dark_theme: bool = true) -> Color:
	return color_for(str(status.get("color_key", "modified")), dark_theme)
