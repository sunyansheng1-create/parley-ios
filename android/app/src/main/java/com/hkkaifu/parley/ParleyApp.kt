package com.hkkaifu.parley

import android.app.Application

class ParleyApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Matrix.init(this)
    }
}
