/*
 * Copyright (c) 2010-2017 OTClient <https://github.com/edubart/otclient>
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */

#ifndef CREATURE_H
#define CREATURE_H

#include "thing.h"
#include "outfit.h"
#include "tile.h"
#include "mapview.h"
#include <framework/core/scheduledevent.h>
#include <framework/core/declarations.h>
#include <framework/core/timer.h>
#include <framework/graphics/fontmanager.h>
#include <framework/graphics/cachedtext.h>
#include <framework/ui/uiwidget.h>

enum class EchoRaidVisualState : int8 {
    None = -1,
    Warden = 0,
    Empowered = 1
};

 // @bindclass
class Creature : public Thing
{
public:
    enum {
        SHIELD_BLINK_TICKS = 500,
        VOLATILE_SQUARE_DURATION = 1000
    };

    Creature();
    virtual ~Creature();

    virtual void draw(const Point& dest, bool animate = true, LightView* lightView = nullptr);
    virtual void drawOutfit(const Rect& destRect, Otc::Direction direction = Otc::InvalidDirection, const Color& color = Color::white, bool animate = false, bool ui = false, bool oldScaling = false, bool mountOnly = false, bool ignoreDisplacement = false);

    void drawInformation(const Point& point, bool useGray, const Rect& parentRect, int drawFlags);

    bool isInsideOffset(Point offset);

    void setId(uint32 id);
    void setMasterId(uint32 masterId) { m_masterId = masterId; }
    void setName(const std::string& name);
    void setManaPercent(int8 value) { m_manaPercent = value; }
    void setHealthPercent(uint8 healthPercent);
    void setDirection(Otc::Direction direction);
    void setOutfit(const Outfit& outfit);
    void setOutfitColor(const Color& color, int duration);
    void setLight(const Light& light) { m_light = light; }
    void setSpeed(uint16 speed);
    void setBaseSpeed(double baseSpeed);
    void setSkull(uint8 skull);
    void setShield(uint8 shield);
    void setEmblem(uint8 emblem);
    void setType(uint8 type);
    void setVocation(uint8 vocation) { m_vocation = vocation; }
    void setIcon(uint8 icon);
    void setEchoRaidVisualState(int8 state);
    void setSkullTexture(const std::string& filename);
    void setShieldTexture(const std::string& filename, bool blink);
    void setEmblemTexture(const std::string& filename);
    void setTypeTexture(const std::string& filename);
    void setIconTexture(const std::string& filename);
    void setPassable(bool passable) { m_passable = passable; }
    void setSpeedFormula(double speedA, double speedB, double speedC);

    void addTimedSquare(uint8 color);
    void removeTimedSquare() { m_showTimedSquare = false; }

    void showStaticSquare(const Color& color) { m_showStaticSquare = true; m_staticSquareColor = color; }
    void hideStaticSquare() { m_showStaticSquare = false; }
    // Persistent server-owned PvP state, independent of target/hover squares.
    void setPvpSquare(uint8 color) { m_showPvpSquare = color != 0xff; m_pvpSquareColor = Color::from8bit(color); }

    void setInformationColor(const Color& color) { m_useCustomInformationColor = true; m_informationColor = color; }
    void resetInformationColor() { m_useCustomInformationColor = false; setHealthPercent(getHealthPercent());  }

    Point getInformationOffset() { return m_informationOffset; }
    void setInformationOffset(int x, int y) { m_informationOffset = Point(x, y); }

    void setText(const std::string& text, const Color& color);
    std::string getText();
    void clearText() { setText("", Color::white); }

    void setTitle(const std::string& title, const std::string& font, const Color& color);
    void clearTitle() { setTitle("", "", Color::white); }
    std::string getTitle() { return m_titleCache.getText(); }

    uint32 getId() { return m_id; }
    uint32 getMasterId() { return m_masterId; }
    std::string getName() { return m_name; }
    uint8 getHealthPercent() { return m_healthPercent; }
    int8 getManaPercent() { return m_manaPercent; }
    Otc::Direction getDirection() { return m_direction; }
    Otc::Direction getWalkDirection() { return m_walkDirection; }
    Outfit getOutfit() { return m_outfit; }
    Light getLight() { return m_light; }
    uint16 getSpeed() { return m_speed; }
    double getBaseSpeed() { return m_baseSpeed; }
    uint8 getSkull() { return m_skull; }
    uint8 getShield() { return m_shield; }
    uint8 getEmblem() { return m_emblem; }
    uint8 getType() { return m_type; }
    uint8 getVocation() { return m_vocation; }
    uint8 getIcon() { return m_icon; }
    int8 getEchoRaidVisualState() { return static_cast<int8>(m_echoRaidVisualState); }
    void addCreatureIcon(uint8 iconId, uint8 category, uint16_t count);
    void clearCreatureIcons();
    const std::vector<std::tuple<uint8_t, uint8_t, uint16_t>>& getCreatureIcons() const { return m_creatureIcons; }
    bool isPassable() { return m_passable; }
    Point getDrawOffset();
    uint16 getStepDuration(bool ignoreDiagonal = false, Otc::Direction dir = Otc::InvalidDirection);
    Point getWalkOffset(bool inNextFrame = false) { return inNextFrame ? m_walkOffsetInNextFrame : m_walkOffset; }
    Position getLastStepFromPosition() { return m_lastStepFromPosition; }
    Position getLastStepToPosition() { return m_lastStepToPosition; }
    float getStepProgress() { return m_walkTimer.ticksElapsed() / getStepDuration(); }
    int getStepTicksLeft() { return getStepDuration() - m_walkTimer.ticksElapsed(); }
    ticks_t getWalkTicksElapsed() { return m_walkTimer.ticksElapsed(); }
    double getSpeedFormula(Otc::SpeedFormula formula) { return m_speedFormula[formula]; }
    bool hasSpeedFormula();
    std::array<double, Otc::LastSpeedFormula> getSpeedFormulaArray() { return m_speedFormula; }
    virtual Point getDisplacement();
    virtual int getDisplacementX();
    virtual int getDisplacementY();
    bool usesNegativeDisplacement() const;
    virtual int getExactSize(int layer = 0, int xPattern = 0, int yPattern = 0, int zPattern = 0, int animationPhase = 0);
    PointF getJumpOffset() { return m_jumpOffset; }
    bool isTimedSquareVisible() { return m_showTimedSquare; }
    Color getTimedSquareColor() { return m_timedSquareColor; }
    bool isStaticSquareVisible() { return m_showStaticSquare; }
    Color getStaticSquareColor() { return m_staticSquareColor; }

    void updateShield();

    // walk related
    int getWalkAnimationPhases();
    virtual void turn(Otc::Direction direction);
    void jump(int height, int duration);
    virtual void walk(const Position& oldPos, const Position& newPos);
    virtual void stopWalk();
    void allowAppearWalk(uint16_t stepSpeed) { m_allowAppearWalk = true; m_stepDuration = stepSpeed; }

    bool isWalking() { return m_walking; }
    bool isRemoved() { return m_removed; }
    bool isInvisible() { return m_outfit.getCategory() == ThingCategoryEffect && m_outfit.getAuxId() == 13; }
    bool isDead() { return m_healthPercent <= 0; }
    bool canBeSeen() { return !isInvisible() || isPlayer(); }

    bool isCreature() { return true; }
    bool canShoot(int distance);

    const ThingTypePtr& getThingType();
    ThingType *rawGetThingType();

    virtual void onPositionChange(const Position& newPos, const Position& oldPos);
    virtual void onAppear();
    virtual void onDisappear();
    virtual void onDeath();

    virtual bool isPreWalking() { return false; }
    virtual Position getPrewalkingPosition(bool beforePrewalk = false) { return m_position; }

    TilePtr getWalkingTileOrTile() {
        return m_walkingTile ? m_walkingTile : getTile();
    }

    virtual bool isServerWalking() { return true; }

    void setElevation(uint8 elevation) {
        m_elevation = elevation;
    }
    uint8 getElevation() {
        return m_elevation;
    }

    // widgets
    void addTopWidget(const UIWidgetPtr& widget);
    void addBottomWidget(const UIWidgetPtr& widget);
    void addDirectionalWidget(const UIWidgetPtr& widget);
    void removeTopWidget(const UIWidgetPtr& widget);
    void removeBottomWidget(const UIWidgetPtr& widget);
    void removeDirectionalWidget(const UIWidgetPtr& widget);
    std::list<UIWidgetPtr> getTopWidgets();
    std::list<UIWidgetPtr> getBottomWidgets();
    std::list<UIWidgetPtr> getDirectionalWdigets();
    void clearWidgets();
    void clearTopWidgets();
    void clearBottomWidgets();
    void clearDirectionalWidgets();
    void drawTopWidgets(const Point& rect, const Otc::Direction direction);
    void drawBottomWidgets(const Point& rect, const Otc::Direction direction);

    // progress bar
    uint8 getProgressBarPercent() { return m_progressBarPercent; }
    void setProgressBar(uint32 duration, bool ltr);
    void updateProgressBar(uint32 duration, bool ltr);

protected:
    virtual void updateWalkAnimation(uint8 totalPixelsWalked);
    virtual void updateWalkOffset(uint8 totalPixelsWalked, bool inNextFrame = false);
    void updateWalkingTile();
    virtual void nextWalkUpdate();
    virtual void updateWalk();
    virtual void terminateWalk();

    void updateOutfitColor(Color color, Color finalColor, Color delta, int duration);
    void updateJump();
    void scheduleShieldBlink();
    void cancelShieldBlinkEvent();
    // releases the self-rearming timed events (outfit color, progress bar) so an
    // off-screen or destroyed creature stops burning dispatcher slots
    void cancelTimedEvents();

    uint32 m_id;
    uint32 m_masterId;
    std::string m_name;
    uint8 m_healthPercent;
    int8 m_manaPercent;
    Otc::Direction m_direction;
    Otc::Direction m_walkDirection;
    Outfit m_outfit;
    Light m_light;
    uint16 m_speed;
    double m_baseSpeed;
    uint8 m_skull;
    uint8 m_shield;
    uint8 m_emblem;
    uint8 m_type;
    uint8 m_vocation;
    uint8 m_icon;
    TexturePtr m_skullTexture;
    TexturePtr m_shieldTexture;
    TexturePtr m_emblemTexture;
    TexturePtr m_typeTexture;
    TexturePtr m_iconTexture;
    std::vector<std::tuple<uint8_t, uint8_t, uint16_t>> m_creatureIcons; // iconId, category, count
    std::vector<TexturePtr> m_creatureIconTextures;
    stdext::boolean<true> m_showShieldTexture;
    stdext::boolean<false> m_shieldBlink;
    ScheduledEventPtr m_shieldBlinkEvent;
    stdext::boolean<false> m_passable;
    Color m_timedSquareColor;
    Color m_staticSquareColor;
    Color m_pvpSquareColor;
    stdext::boolean<false> m_showPvpSquare;
    Color m_nameColor;
    stdext::boolean<false> m_showTimedSquare;
    stdext::boolean<false> m_showStaticSquare;
    stdext::boolean<true> m_removed;
    CachedText m_nameCache;
    void updateNameShader();
    PainterShaderProgramPtr m_nameShader;
    uint32_t m_nameShaderGeneration = 0;
    EchoRaidVisualState m_echoRaidVisualState = EchoRaidVisualState::None;
    Color m_informationColor;
    bool m_useCustomInformationColor = false;
    Point m_informationOffset;
    Color m_outfitColor;
    ScheduledEventPtr m_outfitColorUpdateEvent;
    Timer m_outfitColorTimer;
    CachedText m_titleCache;
    Color m_titleColor;

    static std::array<double, Otc::LastSpeedFormula> m_speedFormula;

    // walk related
    int m_walkAnimationPhase;
    uint8 m_walkedPixels;
    uint m_footStep;
    Timer m_walkTimer;
    ticks_t m_footLastStep;
    TilePtr m_walkingTile;
    stdext::boolean<false> m_walking;
    stdext::boolean<false> m_allowAppearWalk;
    ScheduledEventPtr m_walkUpdateEvent;
    ScheduledEventPtr m_walkFinishAnimEvent;
    EventPtr m_disappearEvent;
    Point m_walkOffset;
    Point m_walkOffsetInNextFrame;
    Otc::Direction m_lastStepDirection;
    Position m_lastStepFromPosition;
    Position m_lastStepToPosition;
    Position m_oldPosition;
    uint8 m_elevation = 0;
    uint16 m_stepDuration = 0;

    // jump related
    float m_jumpHeight = 0;
    float m_jumpDuration = 0;
    PointF m_jumpOffset;
    Timer m_jumpTimer;

    // for bot
    StaticTextPtr m_text;

    // widgets
    std::list<UIWidgetPtr> m_bottomWidgets;
    std::list<UIWidgetPtr> m_directionalWidgets;
    std::list<UIWidgetPtr> m_topWidgets;

    // progress bar
    uint8 m_progressBarPercent;
    ScheduledEventPtr m_progressBarUpdateEvent;
    Timer m_progressBarTimer;
};

// @bindclass
class Npc : public Creature
{
public:
    bool isNpc() { return true; }
};

// @bindclass
class Monster : public Creature
{
public:
    bool isMonster() { return true; }
};

#endif
