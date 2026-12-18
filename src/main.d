module main;

import adw.alert_dialog : AlertDialog;
import adw.application : Application;
import gio.types : ApplicationFlags;

import lang : Lang;
import net.http : Http;
import settings : Settings;
import ui.window : StoreWindow;

final class StoreApplication : Application
{
	private enum appId = "se.hezkore.AppImageStore";
	
	private StoreWindow window;
	
	this()
	{
		super(appId, ApplicationFlags.DefaultFlags);
		connectActivate(&onActivate);
	}
	
	private void onActivate()
	{
		if (window is null)
		{
			try
			{
				Http.start();
				openWindow();
			}
			catch (Exception error)
			{
				showStartFailure(error.msg);
				
				return;
			}
		}
		window.present();
	}
	
	private void openWindow()
	{
		Lang.use(Settings.value("General", "language", ""));
		window = new StoreWindow(this, &reopenWindow);
	}
	
	private void showStartFailure(string reason)
	{
		auto dialog = new AlertDialog(Lang.text("start.failed"), reason);
		
		dialog.addResponse("close", Lang.text("button.close"));
		hold();
		dialog.connectClosed(() { release(); });
		dialog.present(null);
	}
	
	private void reopenWindow()
	{
		import glib.global : idleAdd;
		import glib.types : PRIORITY_DEFAULT_IDLE;
		
		idleAdd(PRIORITY_DEFAULT_IDLE, () {
			auto old = window;
			
			old.saveSize();
			openWindow();
			old.destroy();
			window.present();
			window.activateAction("win.settings", null);
			
			return false;
		});
	}
}

/// GLib, GIO and GdkPixbuf read the AppImage's settings once. The store makes them read now, then gives every app
/// it starts the host's values.
private void restoreHostEnvironment()
{
	import std.algorithm : startsWith;
	import std.array : split;
	import gdkpixbuf.pixbuf : Pixbuf;
	import gio.tls_backend : TlsBackend;
	import glib.global : getenv, getSystemDataDirs, listenv, setenv, unsetenv;
	
	enum prefix = "APPIMAGE_ORIG_";
	enum unsetList = prefix ~ "UNSET";
	
	getSystemDataDirs();
	TlsBackend.getDefault();
	Pixbuf.getFormats();
	foreach (name; listenv())
	{
		if (name.startsWith(prefix) && name != unsetList)
		{
			setenv(name[prefix.length .. $], getenv(name), true);
			unsetenv(name);
		}
	}
	foreach (name; getenv(unsetList).split)
	{
		unsetenv(name);
	}
	unsetenv(unsetList);
}

int main(string[] args)
{
	import std.file : chdir;
	import glib.global : getHomeDir;
	
	restoreHostEnvironment();
	// Apps the store opens inherit its folder, and start in the home folder as from a desktop launcher
	chdir(getHomeDir());
	
	return new StoreApplication().run(args);
}
