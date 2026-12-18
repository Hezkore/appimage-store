#!/bin/bash
# Builds and runs the store, or packs it into an AppImage
#
# Usage
#   ./build.sh [DUB_ARGS...] [-- STORE_ARGS...]   build and run
#   ./build.sh --build-only [DUB_ARGS...]           build only
#   ./build.sh --appimage [OUTPUT]                  build the AppImage for this machine's architecture
#
#   OUTPUT  a folder for the AppImage or its full path, the project root by default
#
# The AppImage needs pkg-config, curl, binutils, xxd and zsync, with the development files
# of GTK 4, libadwaita, libsoup 3 and librsvg, glib-networking and the dconf GSettings backend.
# UPDATE_INFO embeds update information and SIGN_KEY signs it with GPG,
# with the passphrase from GPG_PASSPHRASE when it is set.

set -euo pipefail

readonly EXIT_SUCCESS=0
readonly EXIT_ERROR=1

if ! command -v dub &>/dev/null; then
	echo "ERROR: 'dub' is required. Install the D compiler and DUB from https://dlang.org/download.html"
	exit $EXIT_ERROR
fi

print_step() { echo ""; echo "==> $*"; }

# Reads one key of a lang file, empty when the key is missing
lang_key() {
	awk -v key="$2=" 'index($0, key) == 1 { print substr($0, length(key) + 1); exit }' "$1"
}

xml_escape() {
	local text="${1//&/&amp;}"
	
	text="${text//</&lt;}"
	printf '%s' "${text//>/&gt;}"
}

# Downloads url to dest once, and only keeps a file with the pinned sha256
fetch() {
	local url="$1" sha256="$2" dest="$3"
	
	sha256sum -c --status <<< "$sha256  $dest" 2>/dev/null && return
	curl -fsSL "$url" -o "$dest.part"
	if ! sha256sum -c --status <<< "$sha256  $dest.part"; then
		rm -f "$dest.part"
		echo "ERROR: $url does not match its sha256 in constants/project.conf"
		exit $EXIT_ERROR
	fi
	chmod +x "$dest.part"
	mv "$dest.part" "$dest"
}

# Prints the value pinned for this architecture, such as runtime_sha256_x86_64
pinned() {
	local name="${1}_$release_arch"
	
	[[ -v $name ]] || { echo "ERROR: constants/project.conf pins no $name" >&2; exit $EXIT_ERROR; }
	printf '%s' "${!name}"
}

# Embeds a detached signature of the bytes before the .sha256_sig section
sign_image() {
	local appimage="$1" key="$2" section sig_offset sig_size sig_file="$work_dir/signature.asc"
	local -a passphrase_args=()
	
	section=$(readelf -S "$appimage" | awk '/\.sha256_sig/ { found = 1; offset = $5; next } found && !done { print offset, $1; done = 1 }')
	sig_offset=$(( 16#${section% *} ))
	sig_size=$(( 16#${section#* } ))
	[[ -v GPG_PASSPHRASE ]] && passphrase_args=(--pinentry-mode loopback --passphrase-fd 3)
	head -c "$sig_offset" "$appimage" | sha256sum | cut -d' ' -f1 | xxd -r -p \
		| gpg --batch --yes "${passphrase_args[@]}" --detach-sign --armor -u "$key" --output "$sig_file" 3<<< "${GPG_PASSPHRASE:-}"
	if (( $(wc -c < "$sig_file") > sig_size )); then
		echo "ERROR: the signature does not fit in the .sha256_sig section ($sig_size bytes)"
		exit $EXIT_ERROR
	fi
	dd if="$sig_file" of="$appimage" bs=1 seek="$sig_offset" conv=notrunc status=none
	rm -f "$sig_file"
}

# Copies every library the ELF files in the AppDir need, until none is missing.
# Libraries on the AppImage excludelist come from the host.
bundle_libraries() {
	local excluded name soname path is_new=true
	
	excluded="$(grep -o '^[^#[:space:]]*' "$work_dir/excludelist")"
	# ldd misses the libraries that giD opens with dlopen. The binary names each one as base_version.
	for name in $(strings -n 4 appimage-store | grep -xE '[a-z][a-z0-9_.+-]*_[0-9]+' | sort -u); do
		soname="lib${name%_*}.so.${name##*_}"
		grep -qxF "$soname" <<< "$excluded" && continue
		path="$(PATH="$PATH:/sbin:/usr/sbin" ldconfig -p | awk -v soname="$soname" '$1 == soname && !found { print $NF; found = 1 }')"
		[[ -n "$path" ]] && cp -L "$path" "$lib/"
	done
	
	while $is_new; do
		is_new=false
		while read -r name path; do
			[[ -e "$lib/$name" ]] || grep -qxF "$name" <<< "$excluded" && continue
			cp -L "$path" "$lib/$name"
			is_new=true
		done < <(find "$stage" -type f \( -name '*.so*' -o -perm -u+x \) -exec ldd {} + 2>/dev/null \
			| awk '$2 == "=>" && $3 ~ /^\// { print $1, $3 }' | sort -u)
	done
}

write_desktop_file() {
	local lang_file code comment
	
	printf '[Desktop Entry]\nType=Application\nName=%s\nIcon=%s\nExec=appimage-store\n' "$app_name" "$app_id"
	printf 'Categories=System;PackageManager;\nTerminal=false\nStartupNotify=true\n'
	for lang_file in data/lang/*.conf; do
		code="$(basename "$lang_file" .conf)"
		comment="$(lang_key "$lang_file" app.comment)"
		[[ -n "$comment" ]] || continue
		if [[ "$code" == en ]]; then
			printf 'Comment=%s\n' "$comment"
		else
			printf 'Comment[%s]=%s\n' "$code" "$comment"
		fi
	done
}

write_metainfo() {
	local lang_file code lang_attribute summary description line
	
	printf '<?xml version="1.0" encoding="UTF-8"?>\n<component type="desktop-application">\n'
	printf '  <id>%s</id>\n  <name>%s</name>\n' "$app_id" "$(xml_escape "$app_name")"
	for lang_file in data/lang/*.conf; do
		code="$(basename "$lang_file" .conf)"
		lang_attribute=""
		[[ "$code" == en ]] || lang_attribute=" xml:lang=\"$code\""
		summary="$(lang_key "$lang_file" app.comment)"
		[[ -n "$summary" ]] && printf '  <summary%s>%s</summary>\n' "$lang_attribute" "$(xml_escape "${summary%.}")"
	done
	printf '  <description>\n'
	for lang_file in data/lang/*.conf; do
		code="$(basename "$lang_file" .conf)"
		lang_attribute=""
		[[ "$code" == en ]] || lang_attribute=" xml:lang=\"$code\""
		description="$(xml_escape "$(lang_key "$lang_file" app.description)")"
		# Lang files write a line break as \n, and each line becomes a paragraph
		while IFS= read -r line; do
			[[ -n "$line" ]] && printf '    <p%s>%s</p>\n' "$lang_attribute" "$line"
		done <<< "${description//\\n/$'\n'}"
	done
	printf '  </description>\n'
	printf '  <developer id="se.hezkore">\n    <name>Hezkore</name>\n  </developer>\n'
	printf '  <launchable type="desktop-id">%s.desktop</launchable>\n' "$app_id"
	printf '  <metadata_license>CC0-1.0</metadata_license>\n  <project_license>LicenseRef-proprietary</project_license>\n'
	printf '  <url type="homepage">%s</url>\n  <content_rating type="oars-1.1"/>\n' "$homepage"
	printf '  <releases>\n    <release version="%s" date="%s"/>\n  </releases>\n' "$release_version" "$(date +%F)"
	printf '</component>\n'
}

build_appimage() {
	local output="$1" pixbuf_dir datadir icon="data/icons/$app_id.svg"
	local -a tool_args=(--runtime-file "$work_dir/runtime")
	
	print_step "Building the store"
	dub build -b release
	
	print_step "Getting the AppImage tools"
	fetch "${appimagetool_url//ARCH/$release_arch}" "$(pinned appimagetool_sha256)" "$work_dir/appimagetool"
	fetch "${runtime_url//ARCH/$release_arch}" "$(pinned runtime_sha256)" "$work_dir/runtime"
	fetch "$excludelist_url" "$excludelist_sha256" "$work_dir/excludelist"
	
	print_step "Filling the AppDir"
	rm -rf "$stage"
	cp -a AppDir "$stage"
	mkdir -p "$stage/usr/bin" "$lib/gio/modules" "$lib/gdk-pixbuf-2.0" "$stage/usr/share/glib-2.0" \
		"$stage/usr/share/icons/hicolor/scalable/apps" "$stage/usr/share/applications" "$stage/usr/share/metainfo"
	strip -s -o "$stage/usr/bin/appimage-store" appimage-store
	
	# Only TLS and GSettings, since other modules may need libraries the AppImage does not have
	cp "$(pkg-config --variable=giomoduledir gio-2.0)"/lib{giognutls,dconfsettings}.so "$lib/gio/modules/"
	"$(pkg-config --variable=gio_querymodules gio-2.0)" "$lib/gio/modules"
	
	pixbuf_dir="$(pkg-config --variable=gdk_pixbuf_moduledir gdk-pixbuf-2.0)"
	cp -R "$pixbuf_dir" "$lib/gdk-pixbuf-2.0/loaders"
	cp "$(pkg-config --variable=gdk_pixbuf_query_loaders gdk-pixbuf-2.0)" "$lib/gdk-pixbuf-2.0/gdk-pixbuf-query-loaders"
	
	cp -R "$(pkg-config --variable=schemasdir gio-2.0)" "$stage/usr/share/glib-2.0/"
	"$(pkg-config --variable=glib_compile_schemas gio-2.0)" "$stage/usr/share/glib-2.0/schemas"
	
	datadir="$(pkg-config --variable=datadir gio-2.0)"
	cp -R "$datadir/icons/Adwaita" "$stage/usr/share/icons/"
	cp "$datadir/icons/hicolor/index.theme" "$stage/usr/share/icons/hicolor/"
	cp "$icon" "$stage/usr/share/icons/hicolor/scalable/apps/"
	cp "$icon" "$stage/"
	
	write_desktop_file > "$stage/usr/share/applications/$app_id.desktop"
	cp "$stage/usr/share/applications/$app_id.desktop" "$stage/"
	write_metainfo > "$stage/usr/share/metainfo/$app_id.metainfo.xml"
	
	bundle_libraries
	
	print_step "Packing $output"
	[[ -n "${UPDATE_INFO:-}" ]] && tool_args+=(-u "$UPDATE_INFO")
	# appimagetool writes its .zsync to the current folder
	(cd "$(dirname "$output")" && ARCH="$release_arch" VERSION="$release_version" APPIMAGE_EXTRACT_AND_RUN=1 \
		"$work_dir/appimagetool" "${tool_args[@]}" "$stage" "$output")
	[[ -n "${SIGN_KEY:-}" ]] && sign_image "$output" "$SIGN_KEY"
	# Made after signing, since the signature changes the file
	[[ -n "${UPDATE_INFO:-}" ]] && zsyncmake -u "$(basename "$output")" -o "$output.zsync" "$output"
	rm -rf "$stage"
}

declare -a build_args=() run_args=()
mode=run
output=""
while (($#)); do
	case "$1" in
		--build-only) mode=build; shift ;;
		--appimage) mode=appimage; output="${2:-}"; break ;;
		--) shift; run_args=("$@"); break ;;
		*) build_args+=("$1"); shift ;;
	esac
done

[[ -n "$output" ]] && output="$(realpath -m "$output")"
cd "$(dirname "$0")"

if [[ "$mode" != appimage ]]; then
	dub build "${build_args[@]}"
	[[ "$mode" == build ]] && exit $EXIT_SUCCESS
	exec ./appimage-store "${run_args[@]}"
fi

# shellcheck source=settings.conf
source settings.conf
# shellcheck source=constants/project.conf
source constants/project.conf
app_id="$(grep -oP 'appId = "\K[^"]+' src/main.d)"
work_dir="$PWD/build"
stage="$work_dir/AppDir"
lib="$stage/usr/lib"
file_name="$release_name_prefix-$release_version-$release_arch.AppImage"
if [[ -z "$output" ]]; then
	output="$PWD/$file_name"
elif [[ -d "$output" ]]; then
	output="$output/$file_name"
fi
mkdir -p "$work_dir"
build_appimage "$output"
exit $EXIT_SUCCESS
