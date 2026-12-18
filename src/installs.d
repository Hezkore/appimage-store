module installs;

import std.algorithm : canFind;
import std.conv : octal;
import std.file : exists, mkdirRecurse, removeFile = remove, setAttributes;
import std.path : buildPath, dirName;
import std.stdio : stderr;

import gio.app_info : AppInfo;
import gio.async_result : AsyncResult;
import gio.cancellable : Cancellable;
import gio.file : GioFile = File;
import gio.file_monitor : FileMonitor;
import gio.subprocess : Subprocess;
import gio.types : FileMonitorFlags, SubprocessFlags;
import gobject.object : ObjectWrap;

import catalog.app : CatalogApp;
import installed : Installed, InstalledApp;
import lang : Lang;
import net.http : Http;
import settings : AfterDownload, Downloads, Misses, Settings;
import sources : Sources;

enum InstallState
{
	idle,
	finding,
	downloading,
	downloaded,
	/// The AppImage is in its folder, and no app on this computer installs AppImages
	saved,
	/// The AppImage left its folder, and no install of it showed up
	moved,
	installed,
	removing,
}

alias ChangeHandler = void delegate();
/// Shows a message, with a button that opens linkUrl when it is not null
alias MessageHandler = void delegate(string message, string linkUrl);

final class InstallJob
{
	enum installerUrl = "https://github.com/Hezkore/appimage-installer";
	
	private static InstallJob[string] jobs;
	
	InstallState state;
	ulong received;
	ulong total;
	InstalledApp installed;
	
	private const CatalogApp app;
	/// Kept after the file moves, since an installer may name it as its source
	private string filePath;
	/// The catalog and the app's own desktop entry may name it differently
	private string[] names;
	private string failure;
	/// A Lang key, which lets the reason follow a change of language
	private string missKey;
	private Cancellable cancellable;
	private FileMonitor folderWatch;
	/// Reports from a cancelled attempt can arrive late
	private uint attempt;
	private ChangeHandler onChange;
	private MessageHandler onMessage;
	
	static InstallJob of(const ref CatalogApp app)
	{
		if (auto job = app.id in jobs)
		{
			return *job;
		}
		
		auto job = new InstallJob(app);
		
		if (!jobs.length)
		{
			Installed.listen(() {
				foreach (job; jobs)
				{
					job.onInstallsChanged();
				}
			});
		}
		jobs[app.id] = job;
		
		return job;
	}
	
	private this(const ref CatalogApp app)
	{
		this.app = app;
		names = [app.name];
		missKey = Misses.reasonKeyOf(app.id);
		useFile(Downloads.fileOf(app.id));
		refresh();
	}
	
	string note()
	{
		return missKey !is null ? Lang.text(missKey) : failure;
	}
	
	bool isBusy() const
	{
		return state == InstallState.finding || state == InstallState.downloading || state == InstallState.removing;
	}
	
	void addName(string name)
	{
		if (name.length && !names.canFind(name))
		{
			names ~= name;
			refresh();
		}
	}
	
	/// Only the page on screen shows the job
	void attach(ChangeHandler onChange, MessageHandler onMessage)
	{
		this.onChange = onChange;
		this.onMessage = onMessage;
	}
	
	void detach(ChangeHandler onChange)
	{
		if (this.onChange is onChange)
		{
			this.onChange = null;
			onMessage = null;
		}
	}
	
	void refresh()
	{
		if (!isBusy)
		{
			settle();
		}
	}
	
	private void settle()
	{
		installed = Installed.find(filePath, names);
		setState(settledState());
	}
	
	private InstallState settledState()
	{
		if (installed !is null)
		{
			return InstallState.installed;
		}
		if (filePath is null)
		{
			return InstallState.idle;
		}
		if (!exists(filePath))
		{
			return InstallState.moved;
		}
		
		return installer() !is null ? InstallState.downloaded : InstallState.saved;
	}
	
	void start()
	{
		if (isBusy)
		{
			return;
		}
		
		uint thisAttempt = ++attempt;
		
		failure = missKey = null;
		setState(InstallState.finding);
		Sources.findAppImage(app, (string url, string fileName) {
			if (thisAttempt == attempt)
			{
				Misses.forget(app.id);
				download(url, fileName);
			}
		}, (string reasonKey) {
			if (thisAttempt == attempt)
			{
				Misses.remember(app.id, reasonKey);
				missKey = reasonKey;
				stopShort(Lang.text(reasonKey), app.linkUrl("Download"));
			}
		}, (string error) {
			if (thisAttempt == attempt)
			{
				stopShort(error, app.linkUrl("Download"));
			}
		});
	}
	
	/// The download winds down by itself
	void cancel()
	{
		attempt++;
		if (cancellable !is null)
		{
			cancellable.cancel();
		}
		settle();
	}
	
	void open()
	{
		auto handler = installer();
		
		if (!hasFile() || handler is null)
		{
			refresh();
			
			return;
		}
		try
		{
			handler.launch([GioFile.newForPath(filePath)], null);
		}
		catch (Exception error)
		{
			tell(Lang.text("install.open_failed", error.msg));
		}
	}
	
	void launch()
	{
		import gdk.display : Display;
		
		try
		{
			installed.entry.launch(null, Display.getDefault().getAppLaunchContext());
			tell(Lang.text("install.starting_app", installed.entry.getName()));
		}
		catch (Exception error)
		{
			tell(Lang.text("install.launch_failed", error.msg));
		}
	}
	
	void update()
	{
		import gdk.display : Display;
		
		installed.entry.launchAction(installed.updateAction(), Display.getDefault().getAppLaunchContext());
	}
	
	bool removesItself()
	{
		return installed.removeAction() !is null;
	}
	
	void remove()
	{
		Subprocess removal;
		
		try
		{
			removal = Subprocess.new_(actionArguments(installed.removeAction()), SubprocessFlags.None);
		}
		catch (Exception error)
		{
			tell(Lang.text("install.remove_failed", error.msg));
			
			return;
		}
		setState(InstallState.removing);
		removal.waitAsync(null, (ObjectWrap source, AsyncResult result) {
			if (state != InstallState.removing)
			{
				return;
			}
			if (installed.isPresent)
			{
				tell(Lang.text("install.still_installed"));
			}
			settle();
		});
	}
	
	bool trashesAppImage()
	{
		return Installed.isTrashable(installed.appImagePath);
	}
	
	void trash()
	{
		try
		{
			if (trashesAppImage())
			{
				GioFile.newForPath(installed.appImagePath).trash(null);
			}
			GioFile.newForPath(installed.entry.getFilename()).trash(null);
		}
		catch (Exception error)
		{
			tell(Lang.text("install.remove_failed", error.msg));
		}
		refresh();
	}
	
	/// Without the field codes the desktop fills in, such as %f
	private string[] actionArguments(string action)
	{
		import glib.global : shellParseArgv;
		import glib.key_file : KeyFile;
		import glib.types : KeyFileFlags;
		import std.algorithm : filter, map;
		import std.array : array, replace;
		
		auto file = new KeyFile;
		string[] arguments;
		
		file.loadFromFile(installed.entry.getFilename(), KeyFileFlags.None);
		shellParseArgv(file.getString("Desktop Action " ~ action, "Exec"), arguments);
		
		return arguments.filter!(argument => argument == "%%" || !(argument.length == 2 && argument[0] == '%'))
			.map!(argument => argument.replace("%%", "%"))
			.array;
	}
	
	private void onInstallsChanged()
	{
		if (state == InstallState.removing && !installed.isPresent)
		{
			settle();
			
			return;
		}
		refresh();
	}
	
	bool hasFile()
	{
		if (filePath !is null && exists(filePath))
		{
			return true;
		}
		tell(Lang.text("install.file_gone"));
		
		return false;
	}
	
	void showInFolder()
	{
		import gtk.file_launcher : FileLauncher;
		
		if (!hasFile())
		{
			return;
		}
		
		auto launcher = new FileLauncher(GioFile.newForPath(filePath));
		
		launcher.openContainingFolder(null, null, (ObjectWrap source, AsyncResult result) {
			try
			{
				launcher.openContainingFolderFinish(result);
			}
			catch (Exception error)
			{
				tell(Lang.text("install.folder_open_failed", error.msg));
			}
		});
	}
	
	private void download(string url, string fileName)
	{
		string folder = Settings.downloadFolder();
		string saveProblem = prepareSave(folder, fileName);
		uint thisAttempt = attempt;
		
		if (saveProblem !is null)
		{
			stopShort(saveProblem);
			
			return;
		}
		cancellable = new Cancellable;
		received = 0;
		total = 0;
		setState(InstallState.downloading);
		Http.download(url, buildPath(folder, fileName), (ulong receivedNow, ulong totalNow) {
			if (thisAttempt == attempt)
			{
				received = receivedNow;
				total = totalNow;
				changed();
			}
		}, (string savedPath) {
			if (thisAttempt == attempt)
			{
				onSaved(savedPath);
			}
		}, (string error) {
			if (thisAttempt == attempt)
			{
				stopShort(Lang.text("install.download_failed", error));
			}
		}, cancellable);
	}
	
	/// Makes the folder, and gives the reason the file cannot be saved in it, or null
	private static string prepareSave(string folder, string fileName)
	{
		if (!isPlainFileName(fileName))
		{
			return Lang.text("install.unsafe_name", fileName);
		}
		try
		{
			mkdirRecurse(folder);
		}
		catch (Exception error)
		{
			return Lang.text("install.folder_failed", error.msg);
		}
		
		return isWritable(folder) ? null : Lang.text("install.folder_not_writable", folder);
	}
	
	/// A name from a release may hold a path, which would write the file outside the download folder
	private static bool isPlainFileName(string name)
	{
		import std.algorithm : startsWith;
		
		return name.length && !name.canFind('/') && !name.startsWith(".");
	}
	
	private void onSaved(string savedPath)
	{
		if (!isAppImage(savedPath))
		{
			discard(savedPath);
			stopShort(Lang.text("install.not_appimage"));
			
			return;
		}
		try
		{
			setAttributes(savedPath, octal!755);
			Downloads.remember(app.id, savedPath);
		}
		catch (Exception error)
		{
			stopShort(Lang.text("install.not_runnable", error.msg));
			
			return;
		}
		useFile(savedPath);
		settle();
		final switch (Settings.value("Downloads", "afterDownload", AfterDownload.open))
		{
			case AfterDownload.open:
				open();
				break;
			case AfterDownload.showInFolder:
				showInFolder();
				break;
			case AfterDownload.nothing:
				break;
		}
	}
	
	/// An AppImage is an ELF program with "AI" and its format version, 1 or 2, at byte 8
	static bool isAppImage(string path)
	{
		import std.stdio : File;
		
		ubyte[11] header;
		
		try
		{
			auto file = File(path, "rb");
			
			if (file.rawRead(header[]).length < header.length)
			{
				return false;
			}
		}
		catch (Exception error)
		{
			stderr.writeln("The download could not be read: ", error.msg);
			
			return false;
		}
		
		return header[0 .. 4] == "\x7fELF" && header[8 .. 10] == "AI" && (header[10] == 1 || header[10] == 2);
	}
	
	private static void discard(string path)
	{
		try
		{
			removeFile(path);
		}
		catch (Exception error)
		{
			stderr.writeln("The download could not be removed: ", error.msg);
		}
	}
	
	/// Only an app that names an AppImage type counts, since the desktop also offers apps that take any file, such
	/// as an archive manager
	private static AppInfo installer()
	{
		static immutable appImageTypes = ["application/vnd.appimage", "application/x-iso9660-appimage"];
		
		foreach (type; appImageTypes)
		{
			auto preferred = AppInfo.getDefaultForType(type, false);
			auto candidates = (preferred !is null ? [preferred] : null) ~ AppInfo.getAllForType(type);
			
			foreach (candidate; candidates)
			{
				if (candidate.getSupportedTypes().canFind(type))
				{
					return candidate;
				}
			}
		}
		
		return null;
	}
	
	private void useFile(string path)
	{
		filePath = path;
		if (folderWatch !is null)
		{
			folderWatch.cancel();
			folderWatch = null;
		}
		if (path is null)
		{
			return;
		}
		try
		{
			folderWatch = GioFile.newForPath(dirName(path)).monitorDirectory(FileMonitorFlags.WatchMoves, null);
		}
		catch (Exception error)
		{
			stderr.writeln("The download folder cannot be watched: ", error.msg);
			
			return;
		}
		folderWatch.connectChanged((GioFile file, GioFile otherFile) {
			if (isFilePath(file) || isFilePath(otherFile))
			{
				refresh();
			}
		});
	}
	
	private bool isFilePath(GioFile file)
	{
		return file !is null && file.getPath() == filePath;
	}
	
	private void setState(InstallState newState)
	{
		state = newState;
		changed();
	}
	
	private void changed()
	{
		if (onChange !is null)
		{
			onChange();
		}
	}
	
	private void stopShort(string reason, string linkUrl = null)
	{
		tell(reason, linkUrl);
		failure = reason;
		settle();
	}
	
	private static bool isWritable(string folder)
	{
		import core.sys.posix.unistd : access, W_OK;
		import std.string : toStringz;
		
		return access(folder.toStringz, W_OK) == 0;
	}
	
	private void tell(string message, string linkUrl = null)
	{
		if (onMessage !is null)
		{
			onMessage(message, linkUrl);
		}
	}
}
