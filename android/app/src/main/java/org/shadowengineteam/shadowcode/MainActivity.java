package org.shadowengineteam.shadowcode;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Insets;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.os.Handler;
import android.os.Looper;
import android.provider.DocumentsContract;
import android.provider.Settings;
import android.system.ErrnoException;
import android.system.Os;
import android.text.InputType;
import android.util.Base64;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import android.webkit.JavascriptInterface;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.TextView;
import android.widget.Toast;
import android.window.OnBackInvokedDispatcher;

import org.haxe.HXCPP;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Starts Shadow Code, which is a local server here, and shows its page.
 */
public class MainActivity extends Activity
{
	private static final int CHECK_INTERVAL = 20;
	private static final int LOGO_SIZE = 160;
	private static final int CHOOSE_FILES = 1;
	private static final int CHOOSE_FILE = 2;
	private static final int CHOOSE_FOLDER = 3;
	private static final int LOGIN_TIMEOUT = 15000;
	private static final long STACK_SIZE = 16 * 1024 * 1024;

	/**
	 * The server stays when Android makes the activity again.
	 */
	private static boolean isRunning = false;

	private final Handler handler = new Handler(Looper.getMainLooper());
	private FrameLayout root;
	private TextView text;
	private ImageView logo;
	private WebView webView;
	private ValueCallback<Uri[]> chosenFiles;
	private boolean waitsForStorage = false;
	private boolean wasAsked = false;
	/**
	 * While its permission is asked for.
	 */
	private Intent chosenFolder;
	private Documents documents;
	private static final ExecutorService documentThread = Executors.newSingleThreadExecutor();

	@Override
	protected void onCreate(Bundle state)
	{
		super.onCreate(state);
		documents = new Documents(this);

		text = new TextView(this);
		text.setGravity(Gravity.CENTER);
		text.setTextColor(Color.LTGRAY);
		text.setTextSize(16);
		int padding = (int) (24 * getResources().getDisplayMetrics().density);
		text.setPadding(padding, padding, padding, padding);

		root = new FrameLayout(this);
		root.setBackgroundColor(0xFF181818);
		root.addView(text);
		// Looks like Android's own screen for starting apps, until the editor is there
		logo = new ImageView(this);
		logo.setImageDrawable(getApplicationInfo().loadIcon(getPackageManager()));
		int size = (int) (LOGO_SIZE * getResources().getDisplayMetrics().density);
		root.addView(logo, new FrameLayout.LayoutParams(size, size, Gravity.CENTER));
		// Not behind the camera, the bars or the keyboard.
		root.setOnApplyWindowInsetsListener((view, insets) ->
		{
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R)
			{
				Insets used = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
				view.setPadding(used.left, used.top, used.right, used.bottom);
			}
			else
			{
				view.setPadding(insets.getSystemWindowInsetLeft(), insets.getSystemWindowInsetTop(), insets.getSystemWindowInsetRight(), insets.getSystemWindowInsetBottom());
			}

			return insets;
		});
		setContentView(root);
		// Newer versions don't call onBackPressed
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU)
			getOnBackInvokedDispatcher().registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, this::goBack);
		// Android 15 always does this
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R)
			getWindow().setDecorFitsSystemWindows(false);

		// Android gives the one from the game again, but another folder can be open since then
		if (state != null || (getIntent().getFlags() & Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0)
			setIntent(new Intent());
		open(getIntent());
	}

	@Override
	protected void onNewIntent(Intent intent)
	{
		super.onNewIntent(intent);
		setIntent(intent);
		open(intent);
	}

	/**
	 * Without a folder from the game it's the one from the last time, or none.
	 */
	private void open(Intent intent)
	{
		waitsForStorage = false;
		SharedPreferences last = getSharedPreferences("last", MODE_PRIVATE);
		Uri address = intent.getData();
		boolean isFromGame = address != null && address.getQueryParameter("project") != null && address.getQueryParameter("game") != null;
		if (isFromGame)
		{
			save(address.getQueryParameter("project"), address.getQueryParameter("mod"));
			last.edit().putString("game", address.getQueryParameter("game")).putString("root", new File(address.getQueryParameter("project")).getParentFile().getParent()).commit();
		}

		String project = last.getString("project", null);
		if (isFromGame && !canUse(new File(project)))
		{
			askForStorage();
			return;
		}
		if (project != null && !(Documents.isPath(project) ? documents.canUse(project) : new File(project).canWrite()))
			save(null, null);

		// It can be gone after an update, or when the user took it back
		if (!isFromGame && project != null && !Documents.isPath(project) && isInSharedStorage(project) && !canUseStorage())
		{
			if (!wasAsked)
			{
				askAgain(project);
				return;
			}
			save(null, null);
		}

		if (webView == null)
			start();
		else if (isFromGame)
			openInEditor();
	}

	private void save(String project, String mod)
	{
		getSharedPreferences("last", MODE_PRIVATE).edit().putString("project", project).putString("mod", mod).commit();
	}

	/**
	 * The page asks for the folder itself when it's still loading.
	 */
	private void openInEditor()
	{
		try
		{
			copyStubs();
		}
		catch (IOException exception)
		{
			Toast.makeText(this, exception.getMessage(), Toast.LENGTH_LONG).show();
		}
		webView.evaluateJavascript("window.shadowCodeOpen && window.shadowCodeOpen()", null);
	}

	private static boolean canUse(File project)
	{
		return project.isDirectory() ? project.canWrite() : project.mkdirs();
	}

	/**
	 * Shadow Engine can have its files in the shared storage, that needs the same permission here.
	 */
	private void askForStorage()
	{
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && Environment.isExternalStorageManager())
		{
			showProblem("Shadow Code can't use the files of Shadow Engine.\n\nBoth apps have to come from the same release.");
			return;
		}

		showProblem("Shadow Code can't use the files of Shadow Engine.\n\nAllow it to manage all files, then come back.");
		waitsForStorage = true;
		openStorageSettings();
	}

	private void askAgain(String project)
	{
		wasAsked = true;
		new AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
			.setTitle("Allow access to all files?")
			.setMessage("\"" + new File(project).getName() + "\" was open the last time, and Shadow Code isn't allowed to use its files anymore.")
			.setPositiveButton("Allow", (dialog, button) ->
			{
				waitsForStorage = true;
				openStorageSettings();
			})
			.setNegativeButton("Not Now", (dialog, button) -> open(getIntent()))
			.setCancelable(false)
			.show();
	}

	/**
	 * The folders of apps are there too, but need no permission.
	 */
	private static boolean isInSharedStorage(String path)
	{
		return (path.startsWith("/storage/") || path.startsWith("/sdcard/")) && !path.contains("/Android/");
	}

	private void openStorageSettings()
	{
		if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R)
		{
			if (checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED)
				requestPermissions(new String[] {Manifest.permission.WRITE_EXTERNAL_STORAGE}, 0);
			return;
		}

		try
		{
			startActivity(new Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:" + getPackageName())));
		}
		catch (ActivityNotFoundException exception)
		{
			startActivity(new Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION));
		}
	}

	private void showText(String shown)
	{
		text.setText(shown);
		logo.setVisibility(View.GONE);
	}

	private void showProblem(String problem)
	{
		showText(problem);
		// It's behind the editor
		if (webView != null)
			Toast.makeText(this, problem, Toast.LENGTH_LONG).show();
	}

	/**
	 * The app itself can go on, and would keep the page.
	 */
	@Override
	protected void onDestroy()
	{
		super.onDestroy();
		if (webView == null)
			return;

		root.removeView(webView);
		webView.destroy();
	}

	@Override
	protected void onRestart()
	{
		super.onRestart();
		continueAfterStorage();
	}

	@Override
	public void onRequestPermissionsResult(int code, String[] permissions, int[] results)
	{
		continueAfterStorage();
	}

	private void continueAfterStorage()
	{
		if (chosenFolder != null)
		{
			Intent chosen = chosenFolder;
			chosenFolder = null;
			sendPath(getPath(chosen, true));
		}
		if (waitsForStorage)
			open(getIntent());
	}

	private void start()
	{
		File status = new File(getFilesDir(), "status");
		if (!isRunning)
		{
			status.delete();
			SharedPreferences last = getSharedPreferences("last", MODE_PRIVATE);
			String project = last.getString("project", "");
			try
			{
				copyStubs();
				Os.setenv("HOME", getFilesDir().getPath(), true);
				Os.setenv("TMPDIR", getCacheDir().getPath(), true);
				Os.setenv("SHADOW_CODE_STATUS", status.getPath(), true);
				Os.setenv("SHADOW_CODE_PROJECT", Documents.isPath(project) ? "" : project, true);
				Os.setenv("SHADOW_CODE_MOD", last.getString("mod", ""), true);
				Os.setenv("SHADOW_CODE_STUBS", new File(getFilesDir(), "classes.zip").getPath(), true);
			}
			catch (IOException | ErrnoException exception)
			{
				showText("Shadow Code could not start: " + exception.getMessage());
				return;
			}

			isRunning = true;
			new Thread(null, () ->
			{
				System.loadLibrary("ShadowCode");
				GitHttp.prepare();
				HXCPP.main();
			}, "Shadow Code", STACK_SIZE).start();
		}

		waitForStatus(status);
	}

	/**
	 * What mods are compiled with. Each version of the game has its own, so it's taken from the installed one. Ours is for when there's none.
	 */
	private void copyStubs() throws IOException
	{
		File target = new File(getFilesDir(), "classes.zip");
		String game = getSharedPreferences("last", MODE_PRIVATE).getString("game", null);
		try
		{
			copyAsset(game == null ? this : createPackageContext(game, 0), "classes.zip", target);
		}
		catch (IOException | PackageManager.NameNotFoundException exception)
		{
			// The one from the last time still works when the game was removed
			if (!target.exists())
				copyAsset(this, "classes.zip", target);
		}
	}

	private static void copyAsset(Context from, String name, File file) throws IOException
	{
		File copy = new File(file.getPath() + ".new");
		try (InputStream input = from.getAssets().open(name); OutputStream output = new FileOutputStream(copy))
		{
			byte[] buffer = new byte[65536];
			int length;
			while ((length = input.read(buffer)) > 0)
				output.write(buffer, 0, length);
		}

		if (!copy.renameTo(file))
			throw new IOException("Could not write " + file);
	}

	/**
	 * Shadow Code writes the address of the page there, or what went wrong.
	 */
	private void waitForStatus(File status)
	{
		String[] lines = read(status).split("\n", 2);
		if (lines.length < 2)
			handler.postDelayed(() -> waitForStatus(status), CHECK_INTERVAL);
		else if (lines[0].equals("url"))
			show(lines[1]);
		else
			showText(lines[1]);
	}

	private static String read(File file)
	{
		if (!file.exists())
			return "";

		try (FileInputStream input = new FileInputStream(file))
		{
			byte[] content = new byte[(int) file.length()];
			int length = input.read(content);

			return length < 0 ? "" : new String(content, 0, length, StandardCharsets.UTF_8);
		}
		catch (IOException exception)
		{
			return "";
		}
	}

	private void show(String address)
	{
		if (isDestroyed())
			return;

		webView = new WebView(this)
		{
			@Override
			public InputConnection onCreateInputConnection(EditorInfo info)
			{
				InputConnection connection = super.onCreateInputConnection(info);
				if (connection == null || (info.inputType & InputType.TYPE_MASK_CLASS) != InputType.TYPE_CLASS_TEXT)
					return connection;

				// Words aren't corrected, that would be wrong for code
				info.inputType |= InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS;

				return new CodeInputConnection(connection);
			}
		};
		webView.setBackgroundColor(0xFF1F1F1F);
		WebSettings settings = webView.getSettings();
		settings.setJavaScriptEnabled(true);
		settings.setDomStorageEnabled(true);
		// For the sounds of extensions
		settings.setMediaPlaybackRequiresUserGesture(false);
		webView.addJavascriptInterface(new PageInterface(), "shadowCodeApp");
		// Also for its confirm boxes
		webView.setWebChromeClient(new WebChromeClient()
		{
			@Override
			public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback, FileChooserParams params)
			{
				if (chosenFiles != null)
					chosenFiles.onReceiveValue(null);

				chosenFiles = callback;
				try
				{
					startActivityForResult(params.createIntent().putExtra(Intent.EXTRA_ALLOW_MULTIPLE, params.getMode() == FileChooserParams.MODE_OPEN_MULTIPLE), CHOOSE_FILES);
				}
				catch (ActivityNotFoundException exception)
				{
					chosenFiles = null;
					return false;
				}

				return true;
			}
		});
		webView.setWebViewClient(new WebViewClient()
		{
			@Override
			public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request)
			{
				if ("127.0.0.1".equals(request.getUrl().getHost()))
					return false;

				try
				{
					startActivity(new Intent(Intent.ACTION_VIEW, request.getUrl()));
				}
				catch (ActivityNotFoundException exception)
				{
					// Nothing can open it
				}

				return true;
			}

			/**
			 * Android can stop the page to save memory, which would close the app too. Unsaved changes come back from their backups.
			 */
			@Override
			public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail)
			{
				root.removeView(view);
				view.destroy();
				if (view == webView)
				{
					webView = null;
					show(address);
				}

				return true;
			}
		});
		text.setVisibility(View.GONE);
		root.addView(webView, new FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT));
		logo.bringToFront();
		webView.loadUrl(address);
	}

	@Override
	protected void onActivityResult(int request, int result, Intent data)
	{
		if (request == CHOOSE_FILE || request == CHOOSE_FOLDER)
		{
			sendChosen(result == RESULT_OK ? data : null, request == CHOOSE_FOLDER);
			return;
		}

		if (request != CHOOSE_FILES || chosenFiles == null)
			return;

		Uri[] files = null;
		if (result == RESULT_OK && data != null && data.getClipData() != null)
		{
			files = new Uri[data.getClipData().getItemCount()];
			for (int i = 0; i < files.length; i++)
				files[i] = data.getClipData().getItemAt(i).getUri();
		}
		else if (result == RESULT_OK && data != null && data.getData() != null)
		{
			files = new Uri[] {data.getData()};
		}

		chosenFiles.onReceiveValue(files);
		chosenFiles = null;
	}

	private void showBarColor(int color)
	{
		// The page does this once it can be seen
		logo.animate().alpha(0).setDuration(150).withEndAction(() -> logo.setVisibility(View.GONE));
		root.setBackgroundColor(color);
		// Newer versions show what's behind them
		getWindow().setStatusBarColor(color);
		getWindow().setNavigationBarColor(color);
		// Dark icons for bright themes
		getWindow().getDecorView().setSystemUiVisibility(Color.luminance(color) > 0.5 ? View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR : 0);
	}

	private void sendChosen(Intent chosen, boolean isFolder)
	{
		if (chosen == null || chosen.getData() == null)
		{
			sendPath(null);
			return;
		}

		// Without the permission it looks like the folder can be read, but only pictures and videos are in it
		boolean isHidden = getFile(chosen.getData(), isFolder) != null && isShared(chosen.getData()) && !canUseStorage();
		if (!isHidden || !isFolder)
		{
			sendPath(getPath(chosen, isFolder));
			return;
		}

		new AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
			.setTitle("Allow access to all files?")
			.setMessage("Building a mod needs it. Without it you can still edit the files of this folder.")
			.setPositiveButton("Allow", (dialog, button) ->
			{
				chosenFolder = chosen;
				openStorageSettings();
			})
			.setNegativeButton("Only This Folder", (dialog, button) -> sendPath(getPath(chosen, true)))
			.setOnCancelListener((dialog) -> sendPath(null))
			.show();
	}

	/**
	 * @return The real path when that can be used, null when nothing works.
	 */
	private String getPath(Intent chosen, boolean isFolder)
	{
		Uri document = chosen.getData();
		File file = getFile(document, isFolder);
		if (file != null && file.canRead() && (!isShared(document) || canUseStorage()))
			return file.getPath();

		try
		{
			return documents.add(document, isFolder, chosen.getFlags());
		}
		catch (IOException | RuntimeException exception)
		{
			Toast.makeText(this, "It could not be opened: " + exception.getMessage(), Toast.LENGTH_LONG).show();

			return null;
		}
	}

	private void sendPath(String path)
	{
		if (webView != null)
			webView.evaluateJavascript("window.shadowCodeChosen(" + (path == null ? "null" : JSONObject.quote(path)) + ")", null);
	}

	/**
	 * Every app can use these with the permission for it.
	 */
	private static boolean isShared(Uri document)
	{
		String owner = document.getAuthority();

		return "com.android.externalstorage.documents".equals(owner) || "com.android.providers.downloads.documents".equals(owner);
	}

	private boolean canUseStorage()
	{
		return Build.VERSION.SDK_INT >= Build.VERSION_CODES.R ? Environment.isExternalStorageManager() : checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED;
	}

	/**
	 * Haxe needs real files, not the documents that the dialog of Android gives.
	 *
	 * @return Null when it isn't one, like in a cloud. Other apps don't have to allow it.
	 */
	private static File getFile(Uri document, boolean isFolder)
	{
		String id = isFolder ? DocumentsContract.getTreeDocumentId(document) : DocumentsContract.getDocumentId(document);
		// The ones of Shadow Engine and others are the path already
		if (id.startsWith("/"))
			return new File(id);
		if (id.startsWith("raw:"))
			return new File(id.substring(4));
		if (id.equals("downloads"))
			return Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS);
		if (!"com.android.externalstorage.documents".equals(document.getAuthority()))
			return null;

		int end = id.indexOf(':');
		String storage = id.substring(0, end);
		String path = id.substring(end + 1);
		if (storage.equals("primary"))
			return new File(Environment.getExternalStorageDirectory(), path);
		if (storage.equals("home"))
			return new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS), path);

		return new File("/storage/" + storage, path);
	}

	/**
	 * Closes what's open in the editor first. Then it asks, and goes back to the game. Closing the editor would lose where you were.
	 */
	@Override
	@SuppressWarnings("deprecation")
	public void onBackPressed()
	{
		goBack();
	}

	private void goBack()
	{
		if (webView == null)
		{
			moveTaskToBack(true);
			return;
		}

		webView.evaluateJavascript("window.shadowCodeBack ? window.shadowCodeBack() : false", (used) ->
		{
			if (!"true".equals(used) && !isFinishing())
				askToLeave();
		});
	}

	private void askToLeave()
	{
		new AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
			.setTitle("Leave Shadow Code?")
			.setMessage("It stays open in the background, so you can come back to where you were.")
			.setPositiveButton("Leave", (dialog, button) -> moveTaskToBack(true))
			.setNegativeButton("Stay", null)
			.show();
	}

	/**
	 * @return Null when GitHub wasn't reached.
	 */
	private static String postLogin(String path, String body)
	{
		HttpURLConnection connection = null;
		try
		{
			connection = (HttpURLConnection) new URL("https://github.com/login/" + path).openConnection();
			connection.setConnectTimeout(LOGIN_TIMEOUT);
			connection.setReadTimeout(LOGIN_TIMEOUT);
			connection.setDoOutput(true);
			connection.setRequestProperty("Accept", "application/json");
			connection.setRequestProperty("Content-Type", "application/json");
			try (OutputStream output = connection.getOutputStream())
			{
				output.write(body.getBytes(StandardCharsets.UTF_8));
			}

			try (InputStream input = connection.getResponseCode() < 400 ? connection.getInputStream() : connection.getErrorStream())
			{
				ByteArrayOutputStream content = new ByteArrayOutputStream();
				byte[] buffer = new byte[4096];
				int length;
				while (input != null && (length = input.read(buffer)) > 0)
					content.write(buffer, 0, length);

				return content.toString("UTF-8");
			}
		}
		catch (IOException exception)
		{
			return null;
		}
		finally
		{
			if (connection != null)
				connection.disconnect();
		}
	}

	/**
	 * What the page can use, see client/src/mobile/app.ts. It's only ever our own page.
	 */
	private class PageInterface
	{
		@JavascriptInterface
		public void setKeyboard(boolean visible)
		{
			handler.post(() ->
			{
				InputMethodManager keyboard = (InputMethodManager) getSystemService(INPUT_METHOD_SERVICE);
				if (visible)
				{
					webView.requestFocus();
					keyboard.showSoftInput(webView, 0);
				}
				else
				{
					keyboard.hideSoftInputFromWindow(webView.getWindowToken(), 0);
				}
			});
		}

		@JavascriptInterface
		public void setBarColor(String color)
		{
			handler.post(() -> showBarColor(Color.parseColor(color)));
		}

		@JavascriptInterface
		public String getRoot()
		{
			String root = getSharedPreferences("last", MODE_PRIVATE).getString("root", null);

			return root != null && new File(root).canWrite() ? root : getExternalFilesDir(null).getPath();
		}

		@JavascriptInterface
		public String getLast()
		{
			SharedPreferences last = getSharedPreferences("last", MODE_PRIVATE);

			return new JSONArray(Arrays.asList(last.getString("project", ""), last.getString("mod", ""))).toString();
		}

		@JavascriptInterface
		public void remember(String folder, String mod)
		{
			save(folder, mod);
		}

		/**
		 * Answers with shadowCodeFile, it can take a while.
		 */
		@JavascriptInterface
		public void requestFile(int id, String method, String params, String body)
		{
			documentThread.execute(() ->
			{
				try
				{
					String result = documents.run(method, new JSONObject(params), body == null ? null : Base64.decode(body, Base64.DEFAULT)).toString();
					handler.post(() -> webView.evaluateJavascript("window.shadowCodeFile(" + id + ", " + result + ")", null));
				}
				catch (JSONException exception)
				{
					throw new IllegalStateException(exception);
				}
			});
		}

		@JavascriptInterface
		public void choose(boolean folder)
		{
			Intent intent = new Intent(folder ? Intent.ACTION_OPEN_DOCUMENT_TREE : Intent.ACTION_OPEN_DOCUMENT);
			if (!folder)
				intent.addCategory(Intent.CATEGORY_OPENABLE).setType("*/*");
			handler.post(() -> startActivityForResult(intent, folder ? CHOOSE_FOLDER : CHOOSE_FILE));
		}

		@JavascriptInterface
		public void login(int id, String path, String body)
		{
			new Thread(() ->
			{
				String text = postLogin(path, body);
				handler.post(() ->
				{
					if (webView != null)
						webView.evaluateJavascript("window.shadowCodeLogin(" + id + ", " + (text == null ? "null" : JSONObject.quote(text)) + ")", null);
				});
			}).start();
		}

		@JavascriptInterface
		public void saveAs(String name)
		{
			// With the type of text files some apps add .txt to the name
			Intent intent = new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("application/octet-stream").putExtra(Intent.EXTRA_TITLE, name);
			handler.post(() -> startActivityForResult(intent, CHOOSE_FILE));
		}

		@JavascriptInterface
		public String getClipboard()
		{
			ClipData clip = ((ClipboardManager) getSystemService(CLIPBOARD_SERVICE)).getPrimaryClip();

			return clip == null || clip.getItemCount() == 0 ? "" : clip.getItemAt(0).coerceToText(MainActivity.this).toString();
		}

		@JavascriptInterface
		public void setClipboard(String text)
		{
			((ClipboardManager) getSystemService(CLIPBOARD_SERVICE)).setPrimaryClip(ClipData.newPlainText("Shadow Code", text));
		}
	}
}
