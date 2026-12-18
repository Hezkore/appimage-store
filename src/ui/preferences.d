module ui.preferences;

import std.algorithm : countUntil, map, startsWith;
import std.array : array;

import adw.action_row : ActionRow;
import adw.combo_row : ComboRow;
import adw.preferences_dialog : PreferencesDialog;
import adw.preferences_group : PreferencesGroup;
import adw.preferences_page : PreferencesPage;
import adw.switch_row : SwitchRow;
import adw.toast : Toast;
import gio.async_result : AsyncResult;
import gio.file : GioFile = File;
import glib.error : ErrorWrap;
import glib.global : formatSize, getHomeDir;
import gobject.object : ObjectWrap;
import gtk.box : Box;
import gtk.button : Button;
import gtk.file_dialog : FileDialog;
import gtk.file_launcher : FileLauncher;
import gtk.image : Image;
import gtk.string_list : StringList;
import gtk.types : Align, DialogError, Orientation;
import gtk.window : Window;

import host : Host;
import lang : Lang;
import net.cache : Cache, CacheSize;
import settings : AfterDownload, CatalogCheck, Settings, StartShelf, Style;

private struct Choice(T)
{
	string label;
	T value;
}

final class StorePreferences : PreferencesDialog
{
	private void delegate() onChanged;
	private void delegate() onLanguageChanged;
	private ActionRow folderRow;
	private ActionRow cacheRow;
	
	this(void delegate() onChanged, void delegate() onLanguageChanged)
	{
		super();
		this.onChanged = onChanged;
		this.onLanguageChanged = onLanguageChanged;
		setTitle(Lang.text("settings.title"));
		add(makeGeneralPage());
		add(makeDownloadsPage());
		add(makeStoragePage());
	}
	
	private PreferencesPage makeGeneralPage()
	{
		auto page = makePage(Lang.text("settings.general"), "preferences-system-symbolic");
		auto appearance = makeGroup(page, Lang.text("settings.appearance"), null);
		auto browsing = makeGroup(page, Lang.text("settings.browsing"), null);
		
		appearance.add(makeChoiceRow(Lang.text("settings.language"), null, "General", "language", "",
			[Choice!string(Lang.text("settings.follow_system"), "")]
				~ Lang.languages().map!(code => Choice!string(Lang.nameOf(code), code)).array,
			onLanguageChanged));
		appearance.add(makeChoiceRow(Lang.text("settings.style"), null, "Appearance", "style", Style.system, [
			Choice!Style(Lang.text("settings.follow_system"), Style.system),
			Choice!Style(Lang.text("settings.style.light"), Style.light),
			Choice!Style(Lang.text("settings.style.dark"), Style.dark),
		]));
		
		browsing.add(makeChoiceRow(Lang.text("settings.open_on"), Lang.text("settings.open_on.subtitle"), "Browse", "startOn", StartShelf.newApps, [
			Choice!StartShelf(Lang.text("shelf.new"), StartShelf.newApps),
			Choice!StartShelf(Lang.text("shelf.all"), StartShelf.allApps),
			Choice!StartShelf(Lang.text("settings.open_on.last"), StartShelf.last),
		]));
		browsing.add(makeSwitchRow(Lang.text("settings.hide_incompatible"),
			Lang.text("settings.hide_incompatible.subtitle", Host.glibc()), "Browse", "hideIncompatible", Settings.hidesIncompatibleByDefault));
		browsing.add(makeSwitchRow(Lang.text("settings.hide_without_download"),
			Lang.text("settings.hide_without_download.subtitle"), "Browse", "hideWithoutDownload", Settings.hidesWithoutDownloadByDefault));
		
		return page;
	}
	
	private PreferencesPage makeDownloadsPage()
	{
		auto page = makePage(Lang.text("settings.downloads"), "folder-download-symbolic");
		auto downloads = makeGroup(page, Lang.text("settings.downloads"), null);
		
		folderRow = new ActionRow;
		folderRow.setUseMarkup(false);
		folderRow.setTitle(Lang.text("settings.downloads.folder"));
		folderRow.setSubtitle(shortPath(Settings.downloadFolder()));
		folderRow.addCssClass("property");
		folderRow.addPrefix(Image.newFromIconName("folder-download-symbolic"));
		
		auto choose = makeButton(Lang.text("settings.downloads.choose"), &chooseFolder);
		
		folderRow.addSuffix(choose);
		folderRow.setActivatableWidget(choose);
		downloads.add(folderRow);
		downloads.add(makeChoiceRow(Lang.text("settings.downloads.after"), Lang.text("settings.downloads.after.subtitle"),
			"Downloads", "afterDownload", AfterDownload.open, [
				Choice!AfterDownload(Lang.text("settings.downloads.after.open"), AfterDownload.open),
				Choice!AfterDownload(Lang.text("settings.downloads.after.show"), AfterDownload.showInFolder),
				Choice!AfterDownload(Lang.text("settings.downloads.after.nothing"), AfterDownload.nothing),
			]));
		
		return page;
	}
	
	private PreferencesPage makeStoragePage()
	{
		auto page = makePage(Lang.text("settings.storage"), "drive-harddisk-symbolic");
		auto cache = makeGroup(page, Lang.text("settings.cache"), Lang.text("settings.cache.description"));
		auto catalog = makeGroup(page, Lang.text("settings.catalog"), null);
		auto buttons = new Box(Orientation.Horizontal, 6);
		
		cacheRow = new ActionRow;
		cacheRow.setTitle(Lang.text("settings.cache.size"));
		cacheRow.addCssClass("property");
		buttons.setValign(Align.Center);
		buttons.append(makeButton(Lang.text("settings.cache.open"), &openCacheFolder));
		
		auto clear = makeButton(Lang.text("settings.cache.clear"), &clearCache);
		
		clear.addCssClass("destructive-action");
		buttons.append(clear);
		cacheRow.addSuffix(buttons);
		cache.add(cacheRow);
		measureCache();
		
		cache.add(makeChoiceRow(Lang.text("settings.cache.limit"), Lang.text("settings.cache.limit.subtitle"),
			"Cache", "limitMegabytes", Cache.defaultLimitMegabytes, [
				Choice!int(Lang.text("size.megabytes", 100), 100),
				Choice!int(Lang.text("size.megabytes", 250), 250),
				Choice!int(Lang.text("size.megabytes", 500), 500),
				Choice!int(Lang.text("size.gigabytes", 1), 1000),
				Choice!int(Lang.text("size.gigabytes", 2), 2000),
			], () { Cache.trim(&measureCache); }));
		cache.add(makeChoiceRow(Lang.text("settings.cache.keep"), null, "Cache", "keepDays", Cache.defaultKeepDays, [
			Choice!int(Lang.text("settings.cache.keep.week"), 7),
			Choice!int(Lang.text("settings.cache.keep.month"), 30),
			Choice!int(Lang.text("settings.cache.keep.three_months"), 90),
		], () { Cache.trim(&measureCache); }));
		
		catalog.add(makeChoiceRow(Lang.text("settings.catalog.check"), Lang.text("settings.catalog.check.subtitle"),
			"Catalog", "checkEvery", CatalogCheck.everyStart, [
				Choice!CatalogCheck(Lang.text("settings.catalog.check.start"), CatalogCheck.everyStart),
				Choice!CatalogCheck(Lang.text("settings.catalog.check.hour"), CatalogCheck.hourly),
				Choice!CatalogCheck(Lang.text("settings.catalog.check.day"), CatalogCheck.daily),
			]));
		
		return page;
	}
	
	private static PreferencesPage makePage(string title, string icon)
	{
		auto page = new PreferencesPage;
		
		page.setTitle(title);
		page.setIconName(icon);
		
		return page;
	}
	
	private static PreferencesGroup makeGroup(PreferencesPage page, string title, string description)
	{
		auto group = new PreferencesGroup;
		
		group.setTitle(title);
		if (description !is null)
		{
			group.setDescription(description);
		}
		page.add(group);
		
		return group;
	}
	
	private ComboRow makeChoiceRow(T)(string title, string subtitle, string group, string key, T fallback,
		Choice!T[] choices, void delegate() onSaved = null)
	{
		auto row = new ComboRow;
		auto index = choices.countUntil!(choice => choice.value == Settings.value(group, key, fallback));
		
		row.setTitle(title);
		if (subtitle !is null)
		{
			row.setSubtitle(subtitle);
		}
		row.setModel(new StringList(choices.map!(choice => choice.label).array));
		row.setSelected(index >= 0 ? cast(uint) index : 0);
		row.connectNotify("selected", () { save(group, key, choices[row.getSelected()].value, onSaved); });
		
		return row;
	}
	
	/// The row already shows the new value before the save
	private void save(T)(string group, string key, T value, void delegate() onSaved)
	{
		try
		{
			Settings.setValue(group, key, value);
		}
		catch (Exception error)
		{
			showToast(Lang.text("settings.not_saved", error.msg));
			
			return;
		}
		if (onSaved !is null)
		{
			onSaved();
		}
		changed();
	}
	
	private SwitchRow makeSwitchRow(string title, string subtitle, string group, string key, bool fallback)
	{
		auto row = new SwitchRow;
		
		row.setTitle(title);
		row.setSubtitle(subtitle);
		row.setActive(Settings.value(group, key, fallback));
		row.connectNotify("active", () { save(group, key, row.getActive(), null); });
		
		return row;
	}
	
	private static Button makeButton(string label, void delegate() onClick)
	{
		auto button = new Button;
		
		button.setLabel(label);
		button.setValign(Align.Center);
		button.connectClicked(onClick);
		
		return button;
	}
	
	private void showToast(string message)
	{
		auto toast = new Toast(message);
		
		toast.setUseMarkup(false);
		addToast(toast);
	}
	
	private void changed()
	{
		if (onChanged !is null)
		{
			onChanged();
		}
	}
	
	private void measureCache()
	{
		cacheRow.setSubtitle(Lang.text("settings.cache.measuring"));
		Cache.measure((CacheSize size) {
			cacheRow.setSubtitle(Lang.text(size.files == 1 ? "settings.cache.size.one" : "settings.cache.size.other", formatSize(size.bytes), size.files));
		});
	}
	
	private void clearCache()
	{
		cacheRow.setSubtitle(Lang.text("settings.cache.clearing"));
		Cache.clear(() {
			measureCache();
			showToast(Lang.text("settings.cache.cleared"));
		});
	}
	
	private void openCacheFolder()
	{
		auto launcher = new FileLauncher(GioFile.newForPath(Cache.folder()));
		
		launcher.launch(cast(Window) getRoot(), null, (ObjectWrap source, AsyncResult result) {
			try
			{
				launcher.launchFinish(result);
			}
			catch (Exception error)
			{
				showToast(Lang.text("install.folder_open_failed", error.msg));
			}
		});
	}
	
	private static string shortPath(string path)
	{
		string home = getHomeDir();
		
		return path.startsWith(home ~ "/") ? "~" ~ path[home.length .. $] : path;
	}
	
	private void chooseFolder()
	{
		auto dialog = new FileDialog;
		
		dialog.setTitle(Lang.text("settings.downloads.folder"));
		dialog.setInitialFolder(GioFile.newForPath(Settings.downloadFolder()));
		dialog.selectFolder(cast(Window) getRoot(), null, (ObjectWrap source, AsyncResult result) {
			GioFile folder;
			
			try
			{
				folder = dialog.selectFolderFinish(result);
			}
			catch (ErrorWrap error)
			{
				if (error.code != DialogError.Dismissed)
				{
					showToast(Lang.text("settings.downloads.picker_failed", error.msg));
				}
				
				return;
			}
			try
			{
				Settings.setDownloadFolder(folder.getPath());
			}
			catch (Exception error)
			{
				showToast(Lang.text("settings.downloads.folder_not_saved", error.msg));
				
				return;
			}
			folderRow.setSubtitle(shortPath(folder.getPath()));
		});
	}
}
